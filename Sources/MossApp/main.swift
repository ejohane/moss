import AppKit
import SwiftUI
import MossCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    var window: NSWindow!
    var jotPanel: JotPanelController!
    var settingsWindow: NSWindow?
    lazy var undoManager: MossUndoManager = { let u = MossUndoManager(); u.model = model; return u }()

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { window === self.window ? undoManager : nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.registerFonts()
        buildMenu()
        model.start()

        let root = RootView().environmentObject(model)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.NS.sidebar
        window.isMovableByWindowBackground = true
        window.title = "Moss"
        window.minSize = NSSize(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: root)
        window.setFrameAutosaveName("MossMain")
        if !window.setFrameUsingName("MossMain") { window.center() }
        window.delegate = self
        window.makeKeyAndOrderFront(nil)

        jotPanel = JotPanelController(model: model)
        Updater.shared.start()
        NSApp.activate(ignoringOtherApps: true)

        if ProcessInfo.processInfo.environment["MOSS_SCREENSHOT_MODE"] != nil {
            window.setFrame(NSRect(x: 80, y: 80, width: 1440, height: 900), display: true)
        }
        // MOSS_SNAPSHOT=/path.png renders the main window from inside the app (no Screen Recording permission needed),
        // then quits when MOSS_SNAPSHOT_QUIT=1. Used for screenshot proof and visual regression checks.
        let env = ProcessInfo.processInfo.environment
        if let path = env["MOSS_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["MOSS_SNAPSHOT_DELAY"] ?? "") ?? 3)) { [weak self] in
                if let v = self?.window.contentView { JotPanelController.snapshot(v, to: path) }
                if env["MOSS_SNAPSHOT_QUIT"] == "1" { NSApp.terminate(nil) }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: menu

    private func buildMenu() {
        let main = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        let app = NSMenu(title: "Moss")
        app.addItem(item("About Moss", #selector(showAbout), target: self))
        app.addItem(item("Check for Updates…", #selector(checkForUpdates), target: self))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(showSettings), ",", target: self))
        app.addItem(.separator())
        app.addItem(item("Hide Moss", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Quit Moss", #selector(NSApplication.terminate(_:)), "q"))
        let appItem = NSMenuItem(); appItem.submenu = app; main.addItem(appItem)

        let file = NSMenu(title: "File")
        file.addItem(item("Jot", #selector(startJot), "j", target: self))
        file.addItem(item("Jot on a Blank Page", #selector(newJot), "j", [.command, .option], target: self))
        file.addItem(item("New Note", #selector(newNote), "n", target: self))
        file.addItem(item("Jot Line…", #selector(showJot), "j", [.command, .shift], target: self))
        file.addItem(item("Quick Open…", #selector(quickOpen), "k", target: self))
        file.addItem(.separator())
        file.addItem(item("Import Meetings from Screenshot…", #selector(importScreenshot), "i", [.command, .shift], target: self))
        file.addItem(item("Open Notes Folder in Finder", #selector(revealFolder), target: self))
        file.addItem(item("Choose Notes Folder…", #selector(chooseFolder), target: self))
        file.addItem(.separator())
        file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
        let fileItem = NSMenuItem(); fileItem.submenu = file; main.addItem(fileItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        edit.addItem(item("Undo Last Moss Action", #selector(undoMoss), "z", [.command, .option], target: self))
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)

        let view = NSMenu(title: "View")
        view.addItem(item("Today", #selector(showToday), "0", target: self))
        view.addItem(item("Jots", #selector(showJots), "1", target: self))
        view.addItem(item("Notes", #selector(showWrite), "2", target: self))
        view.addItem(.separator())
        view.addItem(item("Activity", #selector(showActivity), "l", [.command, .shift], target: self))
        view.addItem(item("Zen", #selector(toggleFocus), "f", [.command, .shift], target: self))
        let viewItem = NSMenuItem(); viewItem.submenu = view; main.addItem(viewItem)

        let window = NSMenu(title: "Window")
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        let windowItem = NSMenuItem(); windowItem.submenu = window; main.addItem(windowItem)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    @objc func showAbout() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: "\(v) (\(b))",
                                                     .credits: NSAttributedString(string: "Moss grows around the stone. It never changes the stone.")])
    }
    @objc func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Settings"
            w.titlebarAppearsTransparent = true
            w.backgroundColor = Theme.NS.paper
            w.contentView = NSHostingView(rootView: SettingsView().environmentObject(model))
            w.center()
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
    @objc func newNote() { window.makeKeyAndOrderFront(nil); Task { await model.newNote() } }
    @objc func showJot() { jotPanel.show() }
    @objc func quickOpen() { window.makeKeyAndOrderFront(nil); model.showQuickOpen = true }
    @objc func showToday() { model.goToday() }
    @objc func showJots() { model.go(.jots) }
    @objc func showWrite() { model.go(.writing) }
    @objc func showActivity() { model.go(.activity) }
    @objc func startJot() { window.makeKeyAndOrderFront(nil); model.startJot() }
    @objc func newJot() { window.makeKeyAndOrderFront(nil); model.newJot() }
    /// ⌘⇧F: zen in a note (hides the sidebar, Focus on). On Today or a list, opens a new jot in zen.
    @objc func toggleFocus() {
        if model.route == nil && model.mode == .write { model.zen.toggle() }
        else if model.mode == .jot { model.goToday() }
        else { model.newJot() }
    }
    @objc func undoMoss() { Task { await model.undoLastAI() } }
    @objc func revealFolder() { if let p = model.vaultPath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) } }
    @objc func chooseFolder() { if let url = FolderPicker.choose() { model.open(url) } }
    @objc func importScreenshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.message = "Choose a screenshot of your calendar day"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        model.mode = .today
        Task { await model.importScreenshot(data) }
    }
}

extension Notification.Name {
    static let mossToggleFocus = Notification.Name("mossToggleFocus")
}

enum FolderPicker {
    @MainActor static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder Moss keeps your Markdown notes in. Moss never needs anything else."
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        return panel.runModal() == .OK ? panel.url : nil
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
