import Foundation
import OSLog

/// Privacy-safe counters for failures at the immutable rendering boundary.
/// The renderer records only event counts; model output never enters logs.
nonisolated enum AssistantMarkdownRenderDiagnostics {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var committedPrefixViolations = 0
        var rejectedVisibleReplacements = 0
        var blockRecoveryCount = 0
        var plainTextRecoveryCount = 0
        var invalidFormulaCount = 0
        var manifestValidationFailureCount = 0
        var finalRevisionRebuilds = 0
    }

    nonisolated struct Snapshot: Equatable, Sendable {
        let committedPrefixViolations: Int
        let rejectedVisibleReplacements: Int
        let blockRecoveryCount: Int
        let plainTextRecoveryCount: Int
        let invalidFormulaCount: Int
        let manifestValidationFailureCount: Int
        let finalRevisionRebuilds: Int
    }

    private nonisolated static let storage = Storage()
    private nonisolated static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "LLMClient",
        category: "MarkdownRender"
    )

    nonisolated static func recordCommittedPrefixViolation() {
        storage.lock.withLock {
            storage.committedPrefixViolations += 1
        }
    }

    nonisolated static func recordRejectedVisibleReplacement() {
        storage.lock.withLock {
            storage.rejectedVisibleReplacements += 1
        }
    }

    nonisolated static func recordBlockRecovery() {
        storage.lock.withLock {
            storage.blockRecoveryCount += 1
        }
    }

    nonisolated static func recordPlainTextRecovery() {
        storage.lock.withLock {
            storage.plainTextRecoveryCount += 1
        }
    }

    nonisolated static func recordInvalidFormula() {
        storage.lock.withLock {
            storage.invalidFormulaCount += 1
        }
    }

    nonisolated static func recordManifestValidationFailure() {
        storage.lock.withLock {
            storage.manifestValidationFailureCount += 1
        }
    }

    /// A final revision the visible graph refused and the session rebuilt
    /// from scratch. The answer ends correct,
    /// but it means a ledger rule disagreed with a real stream, so it is
    /// logged, with lengths only.
    nonisolated static func recordFinalRevisionRebuild(
        characterCount: Int,
        blockCount: Int
    ) {
        storage.lock.withLock {
            storage.finalRevisionRebuilds += 1
        }
        logger.error(
            "Final Markdown revision was refused by the painted graph and rebuilt (\(characterCount, privacy: .public) characters, \(blockCount, privacy: .public) blocks)."
        )
    }

    nonisolated static var snapshot: Snapshot {
        storage.lock.withLock {
            Snapshot(
                committedPrefixViolations: storage.committedPrefixViolations,
                rejectedVisibleReplacements: storage.rejectedVisibleReplacements,
                blockRecoveryCount: storage.blockRecoveryCount,
                plainTextRecoveryCount: storage.plainTextRecoveryCount,
                invalidFormulaCount: storage.invalidFormulaCount,
                manifestValidationFailureCount: storage.manifestValidationFailureCount,
                finalRevisionRebuilds: storage.finalRevisionRebuilds
            )
        }
    }
}
