import SwiftUI
import MossCore

/// Write-mode state shared by the editor and the title-bar accessory.
@MainActor
final class WriteSession: ObservableObject {
    static let shared = WriteSession()

    enum Focus: String, CaseIterable {
        case off = "Off", paragraph = "Paragraph", sentence = "Sentence"
        var next: Focus {
            switch self {
            case .off: return .paragraph
            case .paragraph: return .sentence
            case .sentence: return .off
            }
        }
    }

    @Published var focus: Focus = .off
    /// nil follows the default: typewriter scrolling is on whenever Focus is on.
    @Published var typewriterOverride: Bool?
    var typewriter: Bool { typewriterOverride ?? (focus != .off) }

    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .mossToggleFocus, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WriteSession.shared.cycleFocus() }
        }
    }

    func cycleFocus() { focus = focus.next }
    func toggleTypewriter() { typewriterOverride = !typewriter }
}

/// Write mode: the list of Write notes, or the editor for the open note.
struct WriteHome: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.openNoteID != nil {
            WriteEditorScreen()
        } else {
            WriteNoteList()
        }
    }
}

struct WriteEditorScreen: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var editor = EditorController()
    @State private var margin = MarginData()

    static let marginWidth: CGFloat = 230

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let gutter = (geo.size.width - EditorController.columnWidth) / 2
                let showMargin = gutter >= Self.marginWidth + 72 && !margin.isEmpty
                ZStack(alignment: .topLeading) {
                    EditorHost(controller: editor)
                    if showMargin, let id = editor.noteID {
                        ScrollView(showsIndicators: false) {
                            WriteMargin(noteID: id, data: margin) { await flushAndWait() }
                                .padding(.top, EditorController.topPadding + 4)
                                .padding(.bottom, 40)
                        }
                        .frame(width: Self.marginWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .offset(x: geo.size.width - gutter + 48)
                        .opacity(model.focusChromeHidden ? 0.35 : 1)
                    }
                }
            }
            WriteFooter(editor: editor)
                .opacity(model.focusChromeHidden ? 0 : 1)
        }
        .background(Theme.paper)
        .onAppear {
            editor.show(noteID: model.openNoteID, model: model)
            reloadMargin()
        }
        .onChange(of: model.openNoteID) { _, id in
            editor.show(noteID: id, model: model)
            reloadMargin()
        }
        .onChange(of: model.revision) { _, rev in
            editor.vaultChanged(revision: rev)
            reloadMargin()
        }
        .onChange(of: model.mode) { _, _ in editor.flush() }
        .onDisappear {
            editor.flush()
            editor.closePicker()
            model.focusChromeHidden = false
        }
    }

    private func reloadMargin() {
        guard let moss = model.moss, let id = editor.noteID else { margin = MarginData(); return }
        let d = MarginData.load(moss, noteID: id)
        if d != margin { margin = d }
    }

    private func flushAndWait() async {
        editor.flush()
        // Give the chained save a moment to land before the proposal replaces the body.
        for _ in 0..<40 where editor.hasPendingSaves { try? await Task.sleep(nanoseconds: 25_000_000) }
    }
}

struct WriteFooter: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var editor: EditorController

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                Wordmark(size: 14)
                Text(editor.note?.path ?? "").font(Theme.mono(12)).foregroundStyle(Theme.bark).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("AI never edits your text unless you ask")
                .font(Theme.sans(12)).foregroundStyle(Theme.bark).lineLimit(1)
                .fixedSize()
            Text(stats).font(Theme.mono(12)).foregroundStyle(Theme.bark)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .frame(height: 44)
    }

    var stats: String {
        let w = editor.wordCount
        let minutes = w == 0 ? 0 : Int((Double(w) / 230).rounded(.up))
        return "\(w.formatted()) \(w == 1 ? "word" : "words") · \(minutes) min"
    }
}

/// No note open: a calm list of Write notes, newest edit first.
struct WriteNoteList: View {
    @EnvironmentObject var model: AppModel

    var notes: [Note] {
        _ = model.revision
        return model.moss?.index.notes(kind: .note, sortBy: "modified", limit: 300) ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Writing").font(Theme.mono(24, .semibold)).foregroundStyle(Theme.stone)
                    Spacer()
                    Button("New note") { Task { await model.newNote() } }.buttonStyle(QuietButton())
                }
                .padding(.bottom, 28)
                let list = notes
                if list.isEmpty {
                    Text("Nothing written yet. Long thinking goes here, in plain Markdown files you own.")
                        .font(Theme.mono(15)).foregroundStyle(Theme.bark).lineSpacing(8)
                }
                ForEach(list) { n in
                    Button { model.openNote(n.id) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(n.title).font(Theme.mono(17)).foregroundStyle(n.author == .you ? Theme.stone : Theme.moss).lineLimit(1)
                            Text("\(n.words.formatted()) words · edited \(Self.relative(n.modified))")
                                .font(Theme.sans(12)).foregroundStyle(Theme.bark)
                        }
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Rectangle().fill(Theme.rule).frame(height: 1)
                }
            }
            .frame(width: EditorController.columnWidth)
            .padding(.top, EditorController.topPadding)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.paper)
        #if DEBUG
        .onAppear { DebugHooks.listAppeared() }
        #endif
    }

    static func relative(_ d: Date) -> String {
        if Date().timeIntervalSince(d) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: d, relativeTo: Date())
    }
}

/// Title-bar accessory in Write mode: the Focus toggle (⌘⇧F cycles Off → Paragraph → Sentence).
struct WriteToolbarAccessory: View {
    @ObservedObject private var session = WriteSession.shared

    var body: some View {
        let on = session.focus != .off
        Button { session.cycleFocus() } label: {
            Text("Focus: \(session.focus.rawValue)")
                .font(Theme.sans(12, .medium))
                .foregroundStyle(on ? Color.white : Theme.ink3)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.stone : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.clear : Theme.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Focus (⌘⇧F). Typewriter scrolling: ⌘⇧T")
        .accessibilityIdentifier("write-focus")
        .contextMenu {
            Button(session.typewriter ? "Turn Typewriter Scrolling Off" : "Turn Typewriter Scrolling On") { session.toggleTypewriter() }
        }
    }
}
