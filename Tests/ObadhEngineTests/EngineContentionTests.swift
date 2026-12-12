import Foundation
import Testing

/// Guards the property that makes typing responsive on non-flagship hardware: the
/// keystroke path must not be blocked by background suggestion work.
///
/// The literal is computed on the main thread for every keypress and needs no
/// model. Ranking runs on the engine queue and costs milliseconds (the lexicon
/// search, obadh-lm and the ranker). The literal takes no lock, so the two must
/// not contend: a keystroke queued behind milliseconds of unrelated ranking
/// fits between keystrokes on a fast phone but not on a slower one, where the
/// backlog and the visible latency grow without bound while typing.
///
/// If this test starts failing, someone has reintroduced a shared lock.
@Suite(.serialized)
struct EngineContentionTests {
    let engine = EngineTestBundle.client

    @Test func theLiteralIsNotBlockedByBackgroundRanking() async throws {
        let deadline = Date().addingTimeInterval(1.0)
        let load = Thread {
            // Long prefixes: the deepest, most expensive lexicon searches.
            let inputs = ["banglad", "bangladesh", "bangl", "shomporko", "bishwabidyalay"]
            var i = 0
            while Date() < deadline {
                _ = EngineTestBundle.client.rank(committed: "আমি ", keys: inputs[i % inputs.count], gateLimit: 4)
                i += 1
            }
        }
        load.qualityOfService = .userInitiated
        load.start()

        // Let the background thread get inside the search before sampling.
        try await Task.sleep(for: .milliseconds(50))

        var samples: [Double] = []
        while Date() < deadline {
            let t0 = Date()
            _ = engine.literal(forKeys: "bangla")
            samples.append(Date().timeIntervalSince(t0) * 1000)
        }

        // Starvation shows up here first: with a shared lock this loop completes
        // only a few literals in the ~1 s window, against hundreds without one.
        try #require(
            samples.count > 50,
            "only \(samples.count) literals completed in ~1s: the keystroke path is starved by background ranking"
        )
        let sorted = samples.sorted()
        let p90 = sorted[Int(Double(sorted.count) * 0.90)]

        // Unblocked this is microseconds. Sharing a lock with ranking puts it in
        // the millisecond range, so 1.0 ms separates the two cleanly while leaving
        // ample room for scheduling jitter.
        #expect(p90 < 1.0, "literal p90 \(p90) ms under background ranking: the keystroke path is contending")
    }
}
