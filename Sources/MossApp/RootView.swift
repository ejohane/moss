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
                VStack(spacing: 0) {
                    TopBar()
                        .opacity(model.focusChromeHidden ? 0 : 1)
                    HStack(spacing: 0) {
                        if !(model.mode == .write && model.route == nil) {
                            Sidebar().frame(width: 220)
                        }
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            if let toast = model.toast { ToastView(toast: toast).padding(.bottom, 74).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .tint(Theme.moss)
        .animation(.easeOut(duration: 0.18), value: model.toast)
        .animation(.easeOut(duration: 0.25), value: model.focusChromeHidden)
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
            case .jot: JotsView()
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

struct TopBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack {
            Spacer().frame(width: 216)
            Spacer()
            HStack(spacing: 4) {
                ForEach(Mode.allCases) { m in
                    Button { model.mode = m; model.route = nil } label: {
                        Text(m.rawValue)
                            .font(Theme.sans(13, model.mode == m && model.route == nil ? .semibold : .regular))
                            .foregroundStyle(model.mode == m && model.route == nil ? Theme.stone : Theme.bark)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mode-\(m.rawValue)")
                }
            }
            Spacer()
            HStack(spacing: 10) {
                if model.mode == .write && model.route == nil { WriteToolbarAccessory() }
            }
            .frame(width: 216, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Wordmark()
            VStack(alignment: .leading, spacing: 9) {
                nav("Today", active: model.route == nil && model.mode == .today) { model.route = nil; model.mode = .today }
                HStack {
                    nav("Jots", active: model.route == nil && model.mode == .jot) { model.route = nil; model.mode = .jot }
                    Spacer()
                    Text("\(model.jotCount)").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }
                nav("People", active: model.route == .people) { model.route = .people }
                nav("Projects", active: model.route == .topics) { model.route = .topics }
                nav("Writing", active: model.route == .writing) { model.route = .writing }
                nav("Activity", active: model.route == .activity) { model.route = .activity }
            }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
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

    var shortPath: String { (model.vaultPath ?? "").replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    func nav(_ title: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.sans(13, active ? .semibold : .regular)).foregroundStyle(active ? Theme.stone : Theme.ink3)
        }.buttonStyle(.plain)
    }

    func entityLink(_ e: Entity) -> some View {
        Button { model.route = .entity(e.id) } label: {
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
