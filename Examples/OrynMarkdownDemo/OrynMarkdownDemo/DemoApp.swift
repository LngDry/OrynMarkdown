import OrynMarkdown
import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            DemoView(options: .fromLaunchArguments)
        }
    }
}

/// A `bars` fence: one `name, number` per line, drawn as a row each. Rows
/// are only added at the end and the scale is fixed (0 to 100), so nothing
/// already on screen moves while the block is written.
struct Bars {
    var rows: [(name: String, value: Double)]

    /// nil until the first whole line; nil too for lines that are not rows.
    init?(_ source: AssistantContentBlockSource) {
        var lines = source.content.split(separator: "\n", omittingEmptySubsequences: false)
        if !source.isComplete { lines.removeLast() }
        rows = []
        for line in lines {
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let value = Double(parts[1]), (0...100).contains(value) else {
                return nil
            }
            rows.append((parts[0], value))
        }
        if rows.isEmpty { return nil }
    }
}

extension AssistantContentBlock {
    static let bars = AssistantContentBlock("bars", parse: Bars.init) { bars, _ in
        VStack(spacing: 10) {
            ForEach(bars.rows.indices, id: \.self) { index in
                LabeledContent(bars.rows[index].name) {
                    ProgressView(value: bars.rows[index].value, total: 100)
                        .frame(width: 160)
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 20))
    }
}

/// How the demo starts. `-sample <name>` picks a document and `-stream`
/// starts streaming it at launch, so the demo can be run and captured
/// without touching the screen.
struct LaunchOptions {
    var sample: Sample = .overview
    var streams = false

    static var fromLaunchArguments: LaunchOptions {
        let arguments = ProcessInfo.processInfo.arguments
        var options = LaunchOptions()
        if let index = arguments.firstIndex(of: "-sample"),
           arguments.indices.contains(index + 1),
           let sample = Sample(rawValue: arguments[index + 1]) {
            options.sample = sample
        }
        options.streams = arguments.contains("-stream")
        return options
    }
}

enum Mode: String, CaseIterable, Identifiable {
    case full = "Full text"
    case stream = "Streaming"
    var id: String { rawValue }
}

struct DemoView: View {
    @State private var sample: Sample
    @State private var mode: Mode
    @State private var theme: AssistantCodeTheme = .xcode
    @State private var player = StreamPlayer()

    init(options: LaunchOptions) {
        _sample = State(initialValue: options.sample)
        _mode = State(initialValue: options.streams ? .stream : .full)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                answer
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(sample.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .top) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .safeAreaInset(edge: .bottom) {
                if mode == .stream {
                    controls
                }
            }
        }
        .environment(\.assistantCodeTheme, theme)
        .environment(\.assistantContentBlocks, [.bars])
        .onAppear(perform: restart)
        .onChange(of: sample) { restart() }
        .onChange(of: mode) { restart() }
    }

    /// The renderer itself. A different document or a replay gets a new
    /// identity: the view only accepts text that continues what it has.
    @ViewBuilder private var answer: some View {
        switch mode {
        case .full:
            AssistantMarkdownDocumentTextView(
                content: sample.markdown,
                isFinal: true,
                onVisibleContentReady: {}
            )
            .id(sample)
        case .stream:
            AssistantMarkdownDocumentTextView(
                content: player.text,
                isFinal: player.isFinal,
                onVisibleContentReady: {}
            )
            .id(player.runID)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Document", selection: $sample) {
                    ForEach(Sample.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                Label("Document", systemImage: "doc.text")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Code theme", selection: $theme) {
                    ForEach(AssistantCodeTheme.allCases, id: \.self) {
                        Text($0.rawValue.capitalized).tag($0)
                    }
                }
            } label: {
                Label("Code theme", systemImage: "paintpalette")
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            ProgressView(value: player.progress)
            HStack(spacing: 12) {
                Button(player.isPlaying ? "Pause" : "Play",
                       systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.isPlaying ? player.pause() : player.play()
                }
                .disabled(player.isFinal)
                Button("Finish", systemImage: "forward.end.fill") {
                    player.finish()
                }
                .disabled(player.isFinal)
                Spacer()
                Button("Replay", systemImage: "arrow.counterclockwise") {
                    player.replay()
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func restart() {
        player.load(sample.markdown)
        if mode == .stream {
            player.play()
        }
    }
}
