#!/usr/bin/env python3
"""Analyze an opt-in DEBUG timing dump. Requests/frame estimates are not visibility.

Usage: scripts/analyze-typing-timing.py dump.json [--output report.json]
"""
import argparse
import bisect
from collections import Counter, defaultdict
import json
import math
from pathlib import Path


def distribution(values):
    values = sorted(values)
    if not values:
        return {'n': 0, 'p50_ms': None, 'p95_ms': None, 'p99_ms': None, 'max_ms': None}
    def percentile(p):
        index = (len(values) - 1) * p
        lower = int(index)
        return values[lower] + (values[min(lower + 1, len(values) - 1)] - values[lower]) * (index - lower)
    return dict(n=len(values), p50_ms=percentile(.5), p95_ms=percentile(.95), p99_ms=percentile(.99),
                max_ms=values[-1])


def analyze(data):
    if data.get('schemaVersion') != 1:
        raise ValueError('Unsupported timing schema')
    events = data['events']
    previous = -1
    for event in events:
        if event['sequence'] <= previous or not math.isfinite(event['time']):
            raise ValueError('Events must have increasing sequence numbers and finite times')
        previous = event['sequence']
        for field in ('hardwareTime', 'frameTimestamp', 'targetTimestamp'):
            if event.get(field) is not None and not math.isfinite(event[field]):
                raise ValueError('Nonfinite ' + field)
    offset = data['mediaTimeAtStart'] - data['uptimeAtStart']
    grouped = defaultdict(list)
    frames = [e for e in events if e['stage'] == 'frame_opportunity']
    frame_times = [e['time'] for e in frames]
    visual_changes = [e for e in events if e['stage'] in ('highlight_model', 'highlight_clear_model')]
    visual_times = [e['time'] for e in visual_changes]
    for event in events:
        if event.get('contact') is not None:
            grouped[event['contact']].append(event)
    metrics = defaultdict(list)
    contacts = []
    feedback_counts = Counter()
    for identity, trace in sorted(grouped.items()):
        stages = defaultdict(list)
        for event in trace:
            stages[event['stage']].append(event)
        down = stages['touch_down'][0] if stages['touch_down'] else None
        up = stages['touch_up'][0] if stages['touch_up'] else None
        hardware_down = down['hardwareTime'] + offset if down and down.get('hardwareTime') is not None else None
        hardware_up = up['hardwareTime'] + offset if up and up.get('hardwareTime') is not None else None
        terminal = bool(up or stages['touch_cancel'] or stages['tracking_cancel'])
        row = dict(contact=identity, cancelled=bool(stages['touch_cancel'] or stages['tracking_cancel']),
                   accepted=bool(stages['queue_enter']), committed=bool(stages['commit_dispatch']),
                   incomplete=down is None or not terminal, stages_ms={}, feedback=[], suggestion_generations=[])
        def add(name, start, end):
            if start is not None and end is not None:
                delta = (end - start) * 1000
                row['stages_ms'][name] = delta
                metrics[name].append(delta)
        def first(name):
            return stages[name][0]['time'] if stages[name] else None
        add('down_to_handler_receipt', hardware_down, first('touch_down'))
        for stage in ('queue_enter', 'announce', 'highlight_request', 'highlight_model', 'preview_show_request'):
            add('down_to_' + stage, hardware_down, first(stage))
        add('rollover_announcement_wait', first('queue_enter'), first('announce'))
        add('release_to_commit_dispatch', hardware_up, first('commit_dispatch'))
        add('release_receipt_to_commit_dispatch', first('touch_up'), first('commit_dispatch'))
        add('commit_dispatch_to_handler_start', first('commit_dispatch'), first('commit_handler_start'))
        add('commit_handler', first('commit_handler_start'), first('commit_handler_end'))
        if stages['insert_return']:
            last_insert = stages['insert_return'][-1]['time']
            add('release_to_last_insert_return', hardware_up, last_insert)
            add('commit_dispatch_to_last_insert_return', first('commit_dispatch'), last_insert)
        for event in stages['feedback_request']:
            kind = event.get('detail', 'unspecified')
            status = 'suppressed' if event.get('suppressed') else 'requested'
            feedback_counts[kind + ':' + status] += 1
            delta = (event['time'] - hardware_down) * 1000 if hardware_down is not None else None
            row['feedback'].append(dict(kind=kind, suppressed=event.get('suppressed'), down_to_request_ms=delta))
        for kind in ('haptic', 'click'):
            match = next((e for e in stages['feedback_request'] if e.get('detail') == kind), None)
            if match:
                add('down_to_' + kind + '_request_including_suppressed', hardware_down, match['time'])
        for start in stages['suggestion_generation_start']:
            end = next((e for e in stages['suggestion_generation_end'] if e.get('generation') == start.get('generation')), None)
            item = dict(generation=start.get('generation'), outcome=end.get('detail') if end else 'no_end_recorded',
                        duration_ms=(end['time'] - start['time']) * 1000 if end else None)
            row['suggestion_generations'].append(item)
            if end:
                metrics['suggestion_generation_' + item['outcome']].append(item['duration_ms'])
        model = stages['highlight_model'][0] if stages['highlight_model'] else None
        row['initial_highlight_frame_estimate'] = 'unavailable'
        if model:
            i = bisect.bisect_right(frame_times, model['time'])
            change = bisect.bisect_right(visual_times, model['time'])
            # A delayed display-link callback can carry a target already in
            # the past. Never call that a subsequent model-frame estimate.
            while i < len(frames) and (frames[i].get('targetTimestamp') is None or frames[i]['targetTimestamp'] <= model['time']):
                i += 1
            frame = frames[i] if i < len(frames) else None
            if change < len(visual_changes) and (frame is None or visual_changes[change]['time'] < frame['time']):
                row['initial_highlight_frame_estimate'] = 'superseded_before_next_frame_callback'
            elif frame and frame.get('targetTimestamp') is not None:
                row['initial_highlight_frame_estimate'] = 'next_frame_target_estimate_only'
                add('down_to_next_frame_target_estimate', hardware_down, frame['targetTimestamp'])
        row['queue_wait_ms'] = row['stages_ms'].get('release_receipt_to_commit_dispatch')
        contacts.append(row)
    intervals = [(b['frameTimestamp'] - a['frameTimestamp']) * 1000 for a,b in zip(frames, frames[1:])
                 if a.get('frameTimestamp') is not None and b.get('frameTimestamp') is not None]
    warnings = ['Request/model/next-frame estimates do not measure physical visibility, sound, vibration, or host paint.',
                'Hardware-to-media clock calibration is a start-of-session estimate; restart recording after sleep/resume.',
                'Recorder microbenchmark excludes scope/identity hooks, UI/GPU effects, dump/export and total observer overhead.']
    if data.get('droppedEvents', 0):
        warnings.append('Ring wrapped; missing starts/ends are truncated coverage, not zero latency.')
    calls = data.get('recorderCalls', 0)
    return dict(schemaVersion=1, session=data['session'], contactCount=len(contacts), eventCount=len(events),
                droppedEvents=data.get('droppedEvents', 0), frameOpportunities=len(frames),
                coverage=dict(acceptedContacts=sum(c['accepted'] for c in contacts),
                              committedContacts=sum(c['committed'] for c in contacts),
                              incompleteContacts=sum(c['incomplete'] for c in contacts),
                              cancelledContacts=sum(c['cancelled'] for c in contacts),
                              suggestionSpansWithoutEnd=sum(g['outcome'] == 'no_end_recorded' for c in contacts for g in c['suggestion_generations']),
                              highlightsSupersededBeforeFrame=sum(c['initial_highlight_frame_estimate'].startswith('superseded') for c in contacts)),
                frameIntervalMs=distribution(intervals), feedbackCounts=dict(feedback_counts),
                stages={name: distribution(values) for name,values in sorted(metrics.items())}, contacts=contacts,
                recorderOverhead=dict(calls=calls, mean_ns=data.get('recorderTotalSeconds', 0)*1e9/calls if calls else None,
                                      maximum_ns=data.get('recorderMaximumSeconds', 0)*1e9,
                                      benchmark=data.get('benchmark')), warnings=warnings)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dump', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    try:
        report = analyze(json.loads(args.dump.read_text()))
    except (ValueError, KeyError, TypeError) as error:
        parser.error(str(error))
    text = json.dumps(report, indent=2, allow_nan=False) + '\n'
    if args.output:
        args.output.write_text(text)
    print(text, end='')


if __name__ == '__main__':
    main()
