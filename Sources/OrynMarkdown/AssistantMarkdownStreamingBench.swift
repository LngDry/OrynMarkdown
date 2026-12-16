#if DEBUG || ORYN_PERF_DRIVER
import Foundation
import OSLog

/// Temporary device instrumentation: how the main
/// thread cost of one streamed revision grows with the answer, measured on
/// the phone rather than the simulator.
///
/// Not shipped behaviour: the file is behind `DEBUG` (or `ORYN_PERF_DRIVER`
/// for a Release measurement build), and nothing runs unless the process was
/// launched with `ORYN_MD_STREAM_BENCH=1`. It reads
/// `Documents/md-stream-bench.json` -- `[{"name": ..., "markdown": ...}]`,
/// copied in with `devicectl device copy to` -- streams each answer through a
/// fresh `AssistantStreamingMarkdownRenderSession` in fixed steps on the main
/// actor, as the stream runner does, and writes one CSV row per revision to
/// `Documents/md-stream-bench.csv`. No store, no UI, no touch: the same input
/// gives the same revisions, so two builds can be compared directly.
///
/// Optional: `ORYN_MD_STREAM_BENCH_STEP` (48, the runner's default reveal
/// step), `ORYN_MD_STREAM_BENCH_ARM` (a label written into every row),
/// `ORYN_MD_STREAM_BENCH_SETTLE` (5 seconds after launch before the first
/// revision).
///
/// Besides the whole `update`, each row times the three full-text passes the
/// review named, run again on the same prefix: `committedPrefix`, the
/// session projection (`singleOwnerLiveCommittedSource`) and the ledger's
/// normalization (`mutableTailCommittedSource`); and the `phase_*` columns
/// split the `update` itself (`AssistantMarkdownStreamingPhaseClock`).
@MainActor
@_spi(OrynHost) public enum AssistantMarkdownStreamingBench {
    private nonisolated struct Sample: Decodable {
        let name: String
        let markdown: String
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "OrynMarkdown",
        category: "MarkdownStreamingBench"
    )

    public static func runIfRequested() async {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ORYN_MD_STREAM_BENCH"] == "1" else { return }
        let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        )[0]
        let input = documents.appendingPathComponent("md-stream-bench.json")
        let output = documents.appendingPathComponent("md-stream-bench.csv")
        let step = Int(environment["ORYN_MD_STREAM_BENCH_STEP"] ?? "")
            .flatMap { $0 > 0 ? $0 : nil } ?? 48
        let arm = environment["ORYN_MD_STREAM_BENCH_ARM"] ?? "default"
        let settle = Double(environment["ORYN_MD_STREAM_BENCH_SETTLE"] ?? "") ?? 5

        guard let data = try? Data(contentsOf: input),
              let samples = try? JSONDecoder().decode([Sample].self, from: data) else {
            logger.error("No readable md-stream-bench.json in Documents.")
            try? "error,no input\n".write(to: output, atomically: true, encoding: .utf8)
            return
        }
        try? await Task.sleep(for: .seconds(settle))

        let phases = AssistantMarkdownStreamingPhaseClock.Phase.allCases
        var rows = [
            (["arm,sample,revision,characters,update_us,committed_prefix_us,session_projection_us,ledger_normalization_us"]
                + phases.map { "phase_\($0.rawValue)_us" })
                .joined(separator: ",")
        ]
        AssistantMarkdownStreamingPhaseClock.isEnabled = true
        defer { AssistantMarkdownStreamingPhaseClock.isEnabled = false }
        let clock = ContinuousClock()
        func microseconds(_ duration: Duration) -> Int {
            let parts = duration.components
            return Int(parts.seconds) * 1_000_000 + Int(parts.attoseconds / 1_000_000_000_000)
        }
        for sample in samples {
            logger.notice("Bench \(sample.name, privacy: .public): \(sample.markdown.count, privacy: .public) characters.")
            let characters = Array(sample.markdown)
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            var count = 0
            var revision = 0
            while count < characters.count {
                count = min(characters.count, count + step)
                let isFinal = count == characters.count
                let prefix = String(characters[0..<count])

                _ = AssistantMarkdownStreamingPhaseClock.drain()
                var start = clock.now
                session.update(content: prefix, isFinal: isFinal)
                let update = microseconds(clock.now - start)
                let phaseTimes = AssistantMarkdownStreamingPhaseClock.drain()
                AssistantMarkdownStreamingPhaseClock.isEnabled = false
                defer { AssistantMarkdownStreamingPhaseClock.isEnabled = true }

                start = clock.now
                _ = AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: prefix,
                    isFinal: isFinal
                )
                let committedPrefix = microseconds(clock.now - start)

                start = clock.now
                _ = AssistantStreamingMarkdownSourceCommitter.singleOwnerLiveCommittedSource(
                    of: prefix,
                    isFinal: isFinal
                )
                let projection = microseconds(clock.now - start)

                start = clock.now
                _ = AssistantStreamingMarkdownSourceCommitter.mutableTailCommittedSource(
                    of: prefix,
                    isFinal: isFinal
                )
                let ledgerNormalization = microseconds(clock.now - start)

                rows.append(
                    (["\(arm),\(sample.name),\(isFinal ? "final" : String(revision)),\(count),\(update),\(committedPrefix),\(projection),\(ledgerNormalization)"]
                        + phases.map { String(microseconds(phaseTimes[$0] ?? .zero)) })
                        .joined(separator: ",")
                )
                revision += 1
                await Task.yield()
            }
        }
        do {
            try (rows.joined(separator: "\n") + "\n")
                .write(to: output, atomically: true, encoding: .utf8)
            logger.notice("Bench done: \(rows.count - 1, privacy: .public) rows.")
        } catch {
            logger.error("Bench could not write its CSV: \(String(describing: error), privacy: .public)")
        }
    }
}
#endif
