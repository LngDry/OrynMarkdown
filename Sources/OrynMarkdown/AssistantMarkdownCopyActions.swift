import SwiftUI
import UIKit
import UniformTypeIdentifiers

// What the reader can copy from a drawn answer besides selected text: a
// table as CSV, from the edit menu of any of its cells, and a display
// formula's LaTeX, from the menu a long press on it opens.

/// A drawn table, for the edit menu of its cells. A reference: a streamed
/// table keeps one while it grows, so its cells are not updated for it.
nonisolated protocol AssistantMarkdownTableCopySource: AnyObject {
    /// The table as it is now.
    @MainActor var copiedTable: AssistantMarkdownTable { get }
}

/// A table that no longer changes.
nonisolated final class AssistantMarkdownSettledTable: AssistantMarkdownTableCopySource, Sendable {
    let table: AssistantMarkdownTable

    init(_ table: AssistantMarkdownTable) {
        self.table = table
    }

    @MainActor var copiedTable: AssistantMarkdownTable { table }
}

extension EnvironmentValues {
    /// The table the text is in; nil outside one.
    @Entry var assistantMarkdownTableCopySource: (any AssistantMarkdownTableCopySource)?
}

enum AssistantMarkdownCopyMenu {
    /// The system's menu for a selection inside `table`, with the table's own
    /// copy right after the group that holds Copy.
    static func menu(
        for table: any AssistantMarkdownTableCopySource,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu {
        var children = suggestedActions
        children.insert(
            UIAction(title: "Copy Table as CSV") { [weak table] _ in
                guard let table else { return }
                copyCSV(table.copiedTable.csv)
            },
            at: min(1, children.count)
        )
        return UIMenu(children: children)
    }

    /// As text for a text field, and typed for an app that reads CSV.
    private static func copyCSV(_ csv: String) {
        UIPasteboard.general.setItems([[
            UTType.utf8PlainText.identifier: csv,
            UTType.commaSeparatedText.identifier: Data(csv.utf8)
        ]])
    }
}

/// Offers a display formula's LaTeX on a long press, in the menu selected
/// text has. The formula is an image, so there is no text to select.
final class AssistantFormulaCopyInteraction: NSObject, UIEditMenuInteractionDelegate {
    static let title = "Copy LaTeX"

    /// Without delimiters.
    var latex: String
    private weak var view: UIView?
    /// Made by the first long press; most formulas never get one.
    private var editMenu: UIEditMenuInteraction?

    init(latex: String, view: UIView) {
        self.latex = latex
        self.view = view
        super.init()
        view.addGestureRecognizer(
            UILongPressGestureRecognizer(target: self, action: #selector(longPressed))
        )
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let view else { return }
        presentMenu(at: recognizer.location(in: view))
    }

    func presentMenu(at point: CGPoint) {
        guard let view else { return }
        let menu = editMenu ?? UIEditMenuInteraction(delegate: self)
        if editMenu == nil {
            editMenu = menu
            view.addInteraction(menu)
        }
        menu.presentEditMenu(with: UIEditMenuConfiguration(
            identifier: nil,
            sourcePoint: point
        ))
    }

    func dismissMenu() {
        editMenu?.dismissMenu()
    }

    func copyLatex() {
        UIPasteboard.general.string = latex
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        UIMenu(children: [
            UIAction(title: Self.title) { [weak self] _ in self?.copyLatex() }
        ])
    }

    /// The menu points at the formula, not at the finger that covers it; at
    /// the part on screen, when the formula scrolls sideways.
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        guard let view else { return .null }
        guard let window = view.window else { return view.bounds }
        let visible = view.bounds.intersection(view.convert(window.bounds, from: window))
        return visible.isEmpty ? view.bounds : visible
    }
}
