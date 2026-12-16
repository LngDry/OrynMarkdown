#if DEBUG
import QuartzCore
import Synchronization
import SwiftUI

/// Where the Markdown views send their debug timings and counts.
///
/// The host installs one at launch (Oryn: `WorkbenchFreezeProbe`, switched on
/// by `ORYN_FREEZE_PROBE=1`). With none installed, or one that is off, timed
/// work just runs and nothing is recorded.
@_spi(OrynHost) public nonisolated protocol AssistantMarkdownDebugProbe: AnyObject, Sendable {
    var isEnabled: Bool { get }
    func count(_ name: String, by amount: Int)
    func recordDuration(_ name: String, milliseconds: Double)
    func mark(_ line: String)
}

@_spi(OrynHost) public nonisolated enum AssistantMarkdownDebugProbes {
    private static let installed = Mutex<(any AssistantMarkdownDebugProbe)?>(nil)

    static var current: (any AssistantMarkdownDebugProbe)? {
        installed.withLock { $0 }
    }

    public static func install(_ probe: any AssistantMarkdownDebugProbe) {
        installed.withLock { $0 = probe }
    }

    static func count(_ name: String, by amount: Int = 1) {
        current?.count(name, by: amount)
    }

    /// Times `body` into the named duration when the probe is on; otherwise
    /// just runs it.
    static func timed<T>(_ name: String, _ body: () -> T) -> T {
        guard let probe = current, probe.isEnabled else { return body() }
        let started = CACurrentMediaTime()
        let result = body()
        probe.recordDuration(
            name,
            milliseconds: (CACurrentMediaTime() - started) * 1_000
        )
        return result
    }
}

extension EnvironmentValues {
    /// Names a text view for the debug probe's durations (2026-09-26:
    /// foreground streaming judder, reasoning suspected).
    @_spi(OrynHost) @Entry public var freezeProbeLabel: String? = nil
}

/// Step times of one probed text-view update. Each step goes into the probe's
/// per-second totals as `<label>/<step>`; an update longer than a 120 Hz
/// frame is also written out whole, so a spike names its own step.
@MainActor
final class AssistantMarkdownTextViewUpdateLaps {
    private let label: String
    private let started = CACurrentMediaTime()
    private var last: CFTimeInterval
    private var steps: [(String, Double)] = []
    /// Every step's summed time since launch, for offline benchmarks.
    static var totals: [String: Double] = [:]

    init(label: String) {
        self.label = label
        last = started
    }

    func lap(_ step: String) {
        let now = CACurrentMediaTime()
        let milliseconds = (now - last) * 1_000
        last = now
        steps.append((step, milliseconds))
        Self.totals[step, default: 0] += milliseconds
        AssistantMarkdownDebugProbes.current?.recordDuration("\(label)/\(step)", milliseconds: milliseconds)
    }

    func finish(displayLength: Int) {
        let total = (CACurrentMediaTime() - started) * 1_000
        guard total >= 8 else { return }
        let detail = steps
            .map { String(format: "%@ %.1f", $0.0, $0.1) }
            .joined(separator: ", ")
        AssistantMarkdownDebugProbes.current?.mark(String(
            format: "spike %@ %.1f ms at %d chars: %@",
            label, total, displayLength, detail
        ))
    }
}
#endif
