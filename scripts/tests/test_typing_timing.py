import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location('timing_analysis', Path(__file__).resolve().parents[1] / 'analyze-typing-timing.py')
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def dump(events, dropped=0):
    return dict(schemaVersion=1, session=1, mediaTimeAtStart=100, uptimeAtStart=0,
                droppedEvents=dropped, recorderCalls=len(events), recorderTotalSeconds=.0001,
                recorderMaximumSeconds=.00001, events=[dict(sequence=i+1, **e) for i,e in enumerate(events)])


def event(stage, time, contact=1, **kwargs):
    return dict(stage=stage, time=time, contact=contact, **kwargs)


class TimingAnalysisTests(unittest.TestCase):
    def test_request_stages_and_queue_wait_are_separate(self):
        report = MODULE.analyze(dump([
            event('touch_down', 101.002, hardwareTime=1), event('queue_enter', 101.003),
            event('announce', 101.020), event('highlight_model', 101.021),
            event('feedback_request', 101.022, detail='haptic', suppressed=True),
            event('frame_opportunity', 101.025, None, frameTimestamp=101.016, targetTimestamp=101.033),
            event('touch_up', 101.051, hardwareTime=1.05), event('commit_dispatch', 101.060),
            event('insert_return', 101.063)]))
        row = report['contacts'][0]
        self.assertAlmostEqual(row['stages_ms']['down_to_handler_receipt'], 2)
        self.assertAlmostEqual(row['stages_ms']['rollover_announcement_wait'], 17)
        self.assertAlmostEqual(row['stages_ms']['release_to_commit_dispatch'], 10)
        self.assertAlmostEqual(row['queue_wait_ms'], 9)
        self.assertAlmostEqual(row['stages_ms']['release_to_last_insert_return'], 13)
        self.assertEqual(report['feedbackCounts']['haptic:suppressed'], 1)
        self.assertEqual(row['initial_highlight_frame_estimate'], 'next_frame_target_estimate_only')

    def test_cleared_highlight_does_not_get_a_false_frame_estimate(self):
        report = MODULE.analyze(dump([
            event('touch_down', 101, hardwareTime=1), event('highlight_model', 101.001),
            event('highlight_clear_model', 101.002),
            event('frame_opportunity', 101.016, None, frameTimestamp=101, targetTimestamp=101.033)]))
        row = report['contacts'][0]
        self.assertEqual(row['initial_highlight_frame_estimate'], 'superseded_before_next_frame_callback')
        self.assertNotIn('down_to_next_frame_target_estimate', row['stages_ms'])

    def test_late_callback_target_cannot_precede_highlight_model(self):
        report = MODULE.analyze(dump([
            event('touch_down', 101, hardwareTime=1), event('highlight_model', 101.010),
            event('frame_opportunity', 101.011, None, frameTimestamp=100.99, targetTimestamp=101.005),
            event('frame_opportunity', 101.020, None, frameTimestamp=101.005, targetTimestamp=101.033)]))
        self.assertAlmostEqual(report['contacts'][0]['stages_ms']['down_to_next_frame_target_estimate'], 33)

    def test_truncation_reports_missing_endpoints_without_zero_latency(self):
        report = MODULE.analyze(dump([event('touch_up', 101, hardwareTime=1)], dropped=80))
        self.assertTrue(report['contacts'][0]['incomplete'])
        self.assertEqual(report['stages'], {})
        self.assertTrue(any('Ring wrapped' in s for s in report['warnings']))

    def test_held_touch_at_dump_is_incomplete(self):
        report = MODULE.analyze(dump([event('touch_down', 101, hardwareTime=1), event('queue_enter', 101.001)]))
        self.assertTrue(report['contacts'][0]['incomplete'])
        self.assertTrue(report['contacts'][0]['accepted'])
        self.assertFalse(report['contacts'][0]['committed'])

    def test_suggestions_keep_generations_and_stale_outcome(self):
        report = MODULE.analyze(dump([
            event('suggestion_generation_start', 101, generation=3),
            event('suggestion_generation_start', 101.01, generation=4),
            event('suggestion_generation_end', 101.02, generation=3, detail='stale_or_detached')]))
        values = report['contacts'][0]['suggestion_generations']
        self.assertEqual(values[0]['outcome'], 'stale_or_detached')
        self.assertAlmostEqual(values[0]['duration_ms'], 20)
        self.assertEqual(values[1]['outcome'], 'no_end_recorded')

    def test_invalid_sequence_and_nonfinite_clock_are_rejected(self):
        data = dump([event('touch_down', 101, hardwareTime=1), event('touch_up', 102, hardwareTime=2)])
        data['events'][1]['sequence'] = 1
        with self.assertRaises(ValueError): MODULE.analyze(data)
        data = dump([event('touch_down', float('nan'))])
        with self.assertRaises(ValueError): MODULE.analyze(data)


if __name__ == '__main__': unittest.main()
