import AppKit

/// The window's undo manager. On Today, ⌘Z undoes the most recent AI action when there is no typing to undo.
/// Everywhere else (and for typing) it is a normal undo manager.
@MainActor
final class MossUndoManager: UndoManager {
    weak var model: AppModel?

    private var aiMode: Bool {
        guard let model else { return false }
        return model.mode == .today && model.route == nil && !super.canUndo
    }

    override var canUndo: Bool { aiMode || super.canUndo }

    override var undoMenuItemTitle: String { aiMode ? "Undo Last Moss Action" : super.undoMenuItemTitle }

    override func undo() {
        if aiMode, let model { Task { await model.undoLastAI() } } else { super.undo() }
    }
}
