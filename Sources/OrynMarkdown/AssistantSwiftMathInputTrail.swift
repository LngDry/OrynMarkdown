#if DEBUG
import Darwin
import Foundation
import Synchronization

/// The last formula each kind of thread handed to SwiftMath, written before
/// the call. SwiftMath asserts on input it has no rule for, and a debug build
/// stops there with nothing of ours on the stack to say which formula it was
/// (2026-10-01: `MTTypesetter.getInterElementSpace` asserted twice while
/// DeepSeek streamed a root test, and the answer had not been saved yet).
/// After such a crash, copy `Documents/swiftmath-last-input-main.txt` (or
/// `-background.txt`) off the device. One `pwrite`: the bytes are in the
/// kernel's page cache before SwiftMath runs, so the crash cannot lose them.
///
/// Off until the host turns it on (Oryn does in `configureMarkdown()`), so a
/// Debug build of another app writes nothing into its Documents (open-source
/// plan, 12-14). The files are not opened until then either.
@_spi(OrynHost) public nonisolated enum AssistantSwiftMathInputTrail {
    private static let isEnabled = Atomic<Bool>(false)

    /// Starts writing the last formula to `Documents`. Call once at launch.
    public static func enable() {
        isEnabled.store(true, ordering: .relaxed)
    }

    private static let lock = NSLock()
    private static let descriptors: (main: Int32, background: Int32) = {
        let documents = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
        func open(_ name: String) -> Int32 {
            Darwin.open(
                documents.appendingPathComponent(name).path,
                O_WRONLY | O_CREAT,
                0o644
            )
        }
        return (
            open("swiftmath-last-input-main.txt"),
            open("swiftmath-last-input-background.txt")
        )
    }()

    static func record(_ latex: String, renderer: String) {
        guard isEnabled.load(ordering: .relaxed) else { return }
        let descriptor = Thread.isMainThread
            ? descriptors.main
            : descriptors.background
        guard descriptor >= 0 else { return }
        let bytes = Array("\(renderer)\n\(latex)\n".utf8)
        lock.lock()
        defer { lock.unlock() }
        _ = bytes.withUnsafeBytes { buffer in
            pwrite(descriptor, buffer.baseAddress, buffer.count, 0)
        }
        ftruncate(descriptor, off_t(bytes.count))
    }
}
#endif
