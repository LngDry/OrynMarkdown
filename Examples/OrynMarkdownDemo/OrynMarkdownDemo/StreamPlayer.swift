import Foundation
import Observation

/// Plays a document the way a model streams an answer: a few characters at
/// a time, only ever appended, then marked final.
///
/// That is the renderer's input contract. `text` is the whole answer so far
/// and only grows at its end; `isFinal` turns true once and stays true. To
/// start over with different text, the view gets a new identity
/// (`runID`) instead of being fed text that is not a continuation.
@Observable
final class StreamPlayer {
    private(set) var text = ""
    private(set) var isFinal = false
    private(set) var isPlaying = false
    private(set) var runID = UUID()

    /// Characters per step, picked at random in this range like tokens.
    var charactersPerStep = 2...6
    var stepInterval: Duration = .milliseconds(35)

    @ObservationIgnored private var source = ""
    @ObservationIgnored private var position = "".startIndex
    @ObservationIgnored private var task: Task<Void, Never>?

    var progress: Double {
        source.isEmpty ? 0 : Double(text.count) / Double(source.count)
    }

    /// Starts `markdown` from the beginning in a fresh view.
    func load(_ markdown: String) {
        task?.cancel()
        source = markdown
        position = source.startIndex
        text = ""
        isFinal = false
        isPlaying = false
        runID = UUID()
    }

    func play() {
        guard !isFinal, task == nil else { return }
        isPlaying = true
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: self.stepInterval)
                guard !Task.isCancelled else { break }
                if !self.step() { break }
            }
            self?.task = nil
            self?.isPlaying = false
        }
    }

    func pause() {
        task?.cancel()
        task = nil
        isPlaying = false
    }

    /// Delivers the rest at once and marks the answer final.
    func finish() {
        pause()
        text = source
        position = source.endIndex
        isFinal = true
    }

    func replay() {
        load(source)
        play()
    }

    /// Appends the next few characters; returns false once the answer is
    /// complete.
    private func step() -> Bool {
        let count = Int.random(in: charactersPerStep)
        let end = source.index(position, offsetBy: count, limitedBy: source.endIndex) ?? source.endIndex
        text += source[position..<end]
        position = end
        if position == source.endIndex {
            isFinal = true
            return false
        }
        return true
    }
}
