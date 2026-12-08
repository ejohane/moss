import SwiftUI
import MossCore

/// The shell: a quiet gray sidebar and one white page. Zen drops both the sidebar and the page header.
struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack(alignment: .bottom) {
            (model.zen ? Theme.paper : Theme.sidebar).ignoresSafeArea()
            if model.moss == nil {
                OnboardingView().background(Theme.paper)
            } else {
                HStack(spacing: 0) {
                    if !model.zen {
                        Sidebar().frame(width: 232)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    pane
                }
            }
            if let toast = model.toast { ToastView(toast: toast).padding(.bottom, 28).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .tint(Theme.moss)
        .animation(.easeOut(duration: 0.18), value: model.toast)
        .animation(.easeOut(duration: 0.25), value: model.focusChromeHidden)
        .animation(.easeInOut(duration: 0.22), value: model.zen)
        .foregroundStyle(Theme.stone)
        .font(Theme.sans(14))
        .sheet(isPresented: $model.showQuickOpen) { QuickOpenView().environmentObject(model) }
        .sheet(item: $model.importDrafts) { d in ImportPreviewView(drafts: d).environmentObject(model) }
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in handleDrop(providers) }
    }

    var pane: some View {
        VStack(spacing: 0) {
            if model.zen {
                ZenBar().opacity(model.focusChromeHidden ? 0 : 1)
            } else {
                PaneHeader()
                Rectangle().fill(Theme.rule).frame(height: 1)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: model.zen ? 0 : 10))
        .overlay(RoundedRectangle(cornerRadius: model.zen ? 0 : 10).stroke(model.zen ? Color.clear : Theme.paneRing))
        .padding(model.zen ? EdgeInsets() : EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 8))
        .ignoresSafeArea(edges: model.zen ? .all : [])
    }

    @ViewBuilder var content: some View {
        if let route = model.route {
            LibraryView(route: route)
        } else {
            switch model.mode {
            case .today: TodayView()
            case .jot: JotCaptureView()
            case .write: WriteHome()
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        if p.canLoadObject(ofClass: NSImage.self) {
            _ = p.loadDataRepresentation(for: .png) { data, _ in
                if let data { Task { @MainActor in await model.importScreenshot(data) } }
            }
            return true
        }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url, let data = try? Data(contentsOf: url), ["png", "jpg", "jpeg", "heic", "tiff"].contains(url.pathExtension.lowercased()) {
                Task { @MainActor in await model.importScreenshot(data) }
            }
        }
        return true
    }
}

/// Page header: where you are, Search (⌘K), Jot. A note adds Zen.
struct PaneHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.sans(14, .medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if model.route == nil && model.mode != .today { ZenButton() }
            Button { model.showQuickOpen = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium))
                    Text("Search").frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌘K").font(Theme.sans(12))
                }
                .font(Theme.sans(13)).foregroundStyle(Theme.bark)
                .padding(.leading, 10).padding(.trailing, 8)
                .frame(width: 220, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.field))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search")
            Button { model.startJot() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                    Text("Jot")
                }
                .font(Theme.sans(13))
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.paper))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Jot (⌘J)")
            .accessibilityIdentifier("jot")
        }
        .padding(.leading, 20).padding(.trailing, 14)
        .frame(height: 46)
    }

    var title: String {
        _ = model.revision
        switch model.route {
        case .jots: return "Jots"
        case .writing: return "Notes"
        case .people: return "People"
        case .topics: return "Projects"
        case .activity: return "Activity"
        case .entity(let id): return model.moss?.index.entity(id: id)?.name ?? ""
        case nil:
            switch model.mode {
            case .today: return "Today"
            case .jot: return "Jot"
            case .write: return model.openNoteID.flatMap { model.moss?.index.note(id: $0)?.title } ?? "Notes"
            }
        }
    }
}

/// In zen only the way back stays, and it fades while you type.
struct ZenBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            if model.mode == .write { WriteToolbarAccessory() }
            ZenButton()
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }
}

struct ZenButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let capture = model.mode == .jot
        Button { capture ? model.goToday() : model.zen.toggle() } label: {
            Image(systemName: model.zen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink2)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(capture ? "Leave (Esc)" : (model.zen ? "Leave zen (⌘⇧F)" : "Zen (⌘⇧F)"))
        .accessibilityIdentifier("zen")
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(Theme.moss).frame(width: 18, height: 18)
                    .overlay(Circle().fill(Theme.sidebar).frame(width: 6, height: 6))
                Text("Moss").font(Theme.sans(14, .medium)).frame(maxWidth: .infinity, alignment: .leading)
                iconButton("magnifyingglass", help: "Search (⌘K)") { model.showQuickOpen = true }
                iconButton("square.and.pencil", filled: true, help: "New note (⌘N)") { Task { await model.newNote() } }
            }
            .padding(.leading, 8).padding(.trailing, 6)

            VStack(alignment: .leading, spacing: 2) {
                row("Today", "sun.max", active: model.route == nil && model.mode == .today) { model.goToday() }
                row("Notes", "doc", active: model.route == .writing || (model.route == nil && model.mode == .write)) { model.go(.writing) }
                row("Jots", "pencil", active: model.route == .jots) { model.go(.jots) }
                row("People", "person", active: model.route == .people || isEntity(.person)) { model.go(.people) }
                row("Projects", "hexagon", active: model.route == .topics || isEntity(.topic)) { model.go(.topics) }
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    let pins = pinnedNotes
                    let list = pins.isEmpty ? recentNotes : pins
                    if !list.isEmpty {
                        Text(pins.isEmpty ? "Recent" : "Pinned").font(Theme.sans(13)).foregroundStyle(Theme.bark)
                            .padding(.horizontal, 8).padding(.bottom, 4)
                        ForEach(list) { n in noteLink(n) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 44, leading: 10, bottom: 14, trailing: 10))
        .frame(maxHeight: .infinity, alignment: .top)
    }

    func isEntity(_ kind: NoteKind) -> Bool {
        if case .entity(let id) = model.route { return model.moss?.index.entity(id: id)?.kind == kind }
        return false
    }

    var pinnedNotes: [Note] {
        _ = model.revision
        return model.pinned.compactMap { model.moss?.index.note(id: $0) }
    }

    var recentNotes: [Note] {
        _ = model.revision
        return model.moss?.index.notes(kind: .note, sortBy: "modified", limit: 5) ?? []
    }

    func row(_ title: String, _ icon: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 16)
                    .foregroundStyle(active ? Theme.stone : Theme.ink2)
                Text(title).foregroundStyle(Theme.stone)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? Theme.selected : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nav-\(title)")
    }

    func noteLink(_ n: Note) -> some View {
        let open = model.route == nil && model.mode == .write && model.openNoteID == n.id
        return Button { model.openNote(n.id) } label: {
            Text(n.title).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(open ? Theme.selected : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(model.pinned.contains(n.id) ? "Unpin" : "Pin") { model.togglePin(n.id) }
        }
    }

    func iconButton(_ name: String, filled: Bool = false, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13))
                .foregroundStyle(filled ? Theme.stone : Theme.ink2)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(filled ? Theme.paper : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(filled ? Theme.border : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct ToastView: View {
    @EnvironmentObject var model: AppModel
    var toast: AppModel.Toast
    var body: some View {
        HStack(spacing: 14) {
            Text(toast.text).font(Theme.sans(13)).foregroundStyle(toast.byMoss ? Theme.moss : Theme.stone).lineLimit(2)
            if let id = toast.logID {
                Button("Undo") { Task { await model.undo(id); model.toast = nil } }
                    .buttonStyle(.plain).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink3)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white).shadow(color: .black.opacity(0.08), radius: 12, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border.opacity(0.6)))
    }
}

struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Wordmark(size: 72)
            Text("Moss grows around the stone. It never changes the stone.")
                .font(Theme.sans(24, .medium)).tracking(-0.3)
            Text("Your notes are plain Markdown files in a folder you own. Delete Moss tomorrow and you lose nothing. Choose a folder to begin; an empty one is fine, and so is a folder of notes you already have.")
                .font(Theme.sans(15)).foregroundStyle(Theme.ink2).frame(maxWidth: 520, alignment: .leading).lineSpacing(4)
            HStack(spacing: 10) {
                Button("Use ~/Moss") { model.open(URL(fileURLWithPath: NSHomeDirectory() + "/Moss")) }.buttonStyle(QuietButton(filled: true))
                Button("Choose a folder…") { if let url = FolderPicker.choose() { model.open(url) } }.buttonStyle(QuietButton())
            }
        }
        .padding(88)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
