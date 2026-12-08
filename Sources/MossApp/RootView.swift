import SwiftUI
import MossCore

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.paper.ignoresSafeArea()
            if model.moss == nil {
                OnboardingView()
            } else {
                HStack(spacing: 0) {
                    if !model.zen {
                        Sidebar().frame(width: 220)
                            .padding(.top, 52)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    VStack(spacing: 0) {
                        TopBar()
                            .opacity(model.focusChromeHidden ? 0 : 1)
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            if let toast = model.toast { ToastView(toast: toast).padding(.bottom, 74).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .tint(Theme.moss)
        .animation(.easeOut(duration: 0.18), value: model.toast)
        .animation(.easeOut(duration: 0.25), value: model.focusChromeHidden)
        .animation(.easeInOut(duration: 0.22), value: model.zen)
        .foregroundStyle(Theme.stone)
        .sheet(isPresented: $model.showQuickOpen) { QuickOpenView().environmentObject(model) }
        .sheet(item: $model.importDrafts) { d in ImportPreviewView(drafts: d).environmentObject(model) }
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in handleDrop(providers) }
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

/// No mode tabs: Today and the sidebar drive everything. The bar only carries the note's own controls.
struct TopBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            if model.route == nil && model.mode != .today {
                if model.mode == .write && model.zen { WriteToolbarAccessory() }
                ZenButton()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }
}

struct ZenButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let capture = model.mode == .jot
        Button { capture ? model.goToday() : model.zen.toggle() } label: {
            Text(capture ? "Leave" : (model.zen ? "Leave zen" : "Zen"))
                .font(Theme.sans(12, .medium))
                .foregroundStyle(Theme.ink3)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(capture ? "Leave without saving (Esc)" : "Zen (⌘⇧F): hide everything but the text")
        .accessibilityIdentifier("zen")
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Wordmark()
            VStack(alignment: .leading, spacing: 9) {
                nav("Today", active: model.route == nil && model.mode == .today) { model.goToday() }
                HStack {
                    nav("Jots", active: model.route == .jots) { model.go(.jots) }
                    Spacer()
                    Text("\(model.jotCount)").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }
                nav("Notes", active: model.route == .writing) { model.go(.writing) }
                nav("People", active: model.route == .people) { model.go(.people) }
                nav("Projects", active: model.route == .topics) { model.go(.topics) }
                nav("Activity", active: model.route == .activity) { model.go(.activity) }
            }
            HStack(spacing: 8) {
                Button { model.newJot() } label: { Label("Jot", systemImage: "pencil.line") }
                    .help("New jot (⌘J)")
                Button { Task { await model.newNote() } } label: { Label("Note", systemImage: "square.and.pencil") }
                    .help("New note (⌘N)")
            }
            .buttonStyle(QuietButton())
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    let recent = recentNotes
                    if !recent.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("recent").font(Theme.sans(11)).foregroundStyle(Theme.bark)
                            ForEach(recent) { n in noteLink(n) }
                        }
                    }
                    if !model.people.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("people").font(Theme.sans(11)).foregroundStyle(Theme.bark)
                            ForEach(model.people.prefix(8)) { e in entityLink(e) }
                        }
                    }
                    if !model.topics.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("projects").font(Theme.sans(11)).foregroundStyle(Theme.bark)
                            ForEach(model.topics.prefix(8)) { e in entityLink(e) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(shortPath).lineLimit(1).truncationMode(.middle)
                Text("\((model.today?.fileCount ?? 0).formatted()) files · local")
            }
            .font(Theme.sans(11)).foregroundStyle(Theme.bark)
            .onTapGesture { if let p = model.vaultPath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) } }
        }
        .font(Theme.sans(13))
        .foregroundStyle(Theme.ink3)
        .padding(EdgeInsets(top: 4, leading: 28, bottom: 20, trailing: 16))
        .frame(maxHeight: .infinity, alignment: .top)
    }

    var recentNotes: [Note] {
        _ = model.revision
        return model.moss?.index.notes(kind: .note, sortBy: "modified", limit: 6) ?? []
    }

    func noteLink(_ n: Note) -> some View {
        let open = model.route == nil && model.mode == .write && model.openNoteID == n.id
        return Button { model.openNote(n.id) } label: {
            Text(n.title).foregroundStyle(open ? Theme.stone : (n.author == .you ? Theme.ink3 : Theme.moss))
                .fontWeight(open ? .semibold : .regular)
                .lineLimit(1)
        }.buttonStyle(.plain)
    }

    var shortPath: String { (model.vaultPath ?? "").replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    func nav(_ title: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.sans(13, active ? .semibold : .regular)).foregroundStyle(active ? Theme.stone : Theme.ink3)
        }.buttonStyle(.plain)
    }

    func entityLink(_ e: Entity) -> some View {
        Button { model.go(.entity(e.id)) } label: {
            Text(e.name).foregroundStyle(model.route == .entity(e.id) ? Theme.stone : (e.author == .you ? Theme.ink3 : Theme.moss))
                .fontWeight(model.route == .entity(e.id) ? .semibold : .regular)
                .lineLimit(1)
        }.buttonStyle(.plain)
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
