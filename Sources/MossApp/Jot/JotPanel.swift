import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import MossCore

/// The global ⌥Space jot line: a non-activating floating panel, kept alive and just ordered front.
@MainActor
final class JotPanelController: NSObject, NSWindowDelegate {
    let model: AppModel
    let composer: JotComposer
    private let panel: JotPanel
    private let hosting: NSHostingView<JotPanelView>
    private let hotkey = JotHotkey()
    private var currentHotkey = ""
    private var cancellables: Set<AnyCancellable> = []
    private var hiding = false
    private let width: CGFloat = 760

    init(model: AppModel) {
        self.model = model
        composer = JotComposer(model: model)
        panel = JotPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 120),
                         styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                         backing: .buffered, defer: false)
        hosting = NSHostingView(rootView: JotPanelView(composer: composer, hotkeyLabel: "⌥Space"))
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        composer.onFinish = { [weak self] in self?.hide() }
        composer.onOpenMain = { [weak self] in self?.bringMainForward() }
        composer.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.fit() } }
            .store(in: &cancellables)

        hotkey.onPress = { [weak self] in
            let t0 = CFAbsoluteTimeGetCurrent()
            self?.toggle()
            JotPerf.log("hotkey → panel ordered front", since: t0)
            DispatchQueue.main.async { JotPerf.log("hotkey → panel on screen (next runloop)", since: t0) }
        }
        reloadHotkey()
        model.$revision
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.reloadHotkey()
                    self?.composer.invalidateEntities()
                }
            }
            .store(in: &cancellables)

        debugHooks()
    }

    // MARK: hotkey

    /// Re-reads `hotkey` from .moss/config.toml and registers it if it changed.
    func reloadHotkey() {
        let spec = model.moss?.config.hotkey ?? "option+space"
        guard spec != currentHotkey else { return }
        currentHotkey = spec
        if !hotkey.register(spec) {
            NSLog("Moss: could not register the jot hotkey \"\(spec)\"; falling back to option+space")
            if spec != "option+space" { _ = hotkey.register("option+space") }
        }
        if JotPerf.enabled { FileHandle.standardError.write(Data("[moss perf] jot hotkey registered: \(hotkey.registered ?? "none")\n".utf8)) }
        hosting.rootView = JotPanelView(composer: composer, hotkeyLabel: JotHotkeyLabel.pretty(hotkey.registered ?? spec))
    }

    // MARK: show / hide

    func toggle() {
        if panel.isVisible && panel.isKeyWindow { composer.cancel() } else { show() }
    }

    func show() {
        let t0 = CFAbsoluteTimeGetCurrent()
        hiding = false
        position()
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        if let tv = composer.textView { panel.makeFirstResponder(tv) }
        JotPerf.log("show()", since: t0)
    }

    func hide() {
        guard panel.isVisible else { return }
        hiding = true
        panel.orderOut(nil)
        hiding = false
    }

    /// Centered on the screen with the mouse, a third of the way down.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        let size = fittingSize()
        let top = vf.maxY - vf.height * 0.28
        panel.setFrame(NSRect(x: (vf.midX - size.width / 2).rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height), display: false)
    }

    private func fittingSize() -> NSSize {
        hosting.layoutSubtreeIfNeeded()
        let f = hosting.fittingSize
        return NSSize(width: width, height: max(f.height, 60))
    }

    /// Grow or shrink with the text, keeping the top edge where it is.
    private func fit() {
        let size = fittingSize()
        let frame = panel.frame
        guard abs(frame.height - size.height) > 0.5 else { return }
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func bringMainForward() {
        NSApp.activate(ignoringOtherApps: true)
        let main = NSApp.windows.first { $0.frameAutosaveName == "MossMain" } ?? NSApp.windows.first { $0 !== panel && $0.canBecomeMain }
        main?.makeKeyAndOrderFront(nil)
    }

    // Clicking elsewhere closes the line, like Spotlight. What you typed stays for next time.
    func windowDidResignKey(_ notification: Notification) {
        guard !hiding, panel.isVisible, ProcessInfo.processInfo.environment["MOSS_SHOW_JOT_PANEL"] == nil else { return }
        hide()
    }

    // MARK: debug / screenshot hooks (MOSS_SHOW_JOT_PANEL=1, MOSS_JOT_PREFILL="…", MOSS_JOT_IMAGE=/path.png, MOSS_JOT_SUBMIT=1)

    private func debugHooks() {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["MOSS_JOT_SNAPSHOT_DIR"] {
            // Renders the windows from inside the app (no Screen Recording permission needed).
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["MOSS_JOT_SNAPSHOT_DELAY"] ?? "") ?? 4)) { [weak self] in
                guard let self else { return }
                if let main = NSApp.windows.first(where: { $0.frameAutosaveName == "MossMain" })?.contentView {
                    Self.snapshot(main, to: dir + "/jot-mode.png")
                }
                if self.panel.isVisible, let v = self.panel.contentView { Self.snapshot(v, to: dir + "/jot-panel.png") }
            }
        }
        guard env["MOSS_SHOW_JOT_PANEL"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            self.show()
            JotPerf.log("debug show() → ordered front", since: t0)
            if let s = env["MOSS_JOT_PREFILL"] { self.composer.setText(s.replacingOccurrences(of: "\\n", with: "\n")) }
            if let p = env["MOSS_JOT_IMAGE"], let d = try? Data(contentsOf: URL(fileURLWithPath: p)) { self.composer.handleImage(d) }
            if env["MOSS_JOT_SUBMIT"] == "1" || env["MOSS_JOT_SUBMIT"] == "open" {
                let open = env["MOSS_JOT_SUBMIT"] == "open"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { open ? self.composer.submitAndOpen() : self.composer.submit() }
            }
        }
    }
}

/// Borderless panels refuse key status by default; the jot line needs it to take typing.
final class JotPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct JotPanelView: View {
    @ObservedObject var composer: JotComposer
    var hotkeyLabel: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "pencil.line")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Theme.moss)
                    .frame(width: 22, height: 26)
                ZStack(alignment: .topLeading) {
                    if composer.text.isEmpty {
                        Text("What's on your mind?")
                            .font(Theme.sans(20))
                            .foregroundStyle(Theme.syntax)
                            .allowsHitTesting(false)
                    }
                    JotInput(composer: composer, fontSize: 20)
                        .frame(height: composer.textHeight)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, composer.chips.isEmpty ? 18 : 10)

            if !composer.chips.isEmpty {
                JotChipsRow(chips: composer.chips)
                    .padding(.leading, 58).padding(.trailing, 22).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack {
                Text("Goes into today's jots exactly as typed. Moss files it afterwards.")
                Spacer(minLength: 16)
                Text("\(hotkeyLabel) from any app · esc to close").font(Theme.mono(12))
            }
            .font(Theme.sans(12))
            .foregroundStyle(Theme.bark)
            .lineLimit(1)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(Theme.paper)
        }
        .frame(width: 760)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border.opacity(0.7), lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Carbon global hotkey

/// A system-wide hotkey via Carbon `RegisterEventHotKey` (works without accessibility permission).
@MainActor
final class JotHotkey {
    var onPress: (() -> Void)?
    private(set) var registered: String?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4D4F5353 // 'MOSS'

    func register(_ spec: String) -> Bool {
        unregister()
        guard let (code, mods) = Self.parse(spec) else { return false }
        installHandlerIfNeeded()
        var r: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(code, mods, id, GetApplicationEventTarget(), 0, &r)
        guard status == noErr, let r else { return false }
        ref = r
        registered = spec
        return true
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        registered = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user -> OSStatus in
            guard let user, let event else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard hk.signature == JotHotkey.signature else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<JotHotkey>.fromOpaque(user).takeUnretainedValue()
            MainActor.assumeIsolated { me.onPress?() }
            return noErr
        }, 1, &type, me, &handler)
    }

    /// "option+space", "control+option+j", "cmd+shift+k", "ctrl+f5".
    static func parse(_ spec: String) -> (UInt32, UInt32)? {
        var mods: UInt32 = 0
        var code: UInt32?
        for part in spec.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            switch part {
            case "control", "ctrl", "⌃": mods |= UInt32(controlKey)
            case "option", "opt", "alt", "⌥": mods |= UInt32(optionKey)
            case "shift", "⇧": mods |= UInt32(shiftKey)
            case "command", "cmd", "⌘": mods |= UInt32(cmdKey)
            default:
                guard let c = keyCodes[part] else { return nil }
                code = c
            }
        }
        guard let code else { return nil }
        return (code, mods)
    }

    static let keyCodes: [String: UInt32] = {
        var k: [String: UInt32] = [
            "space": UInt32(kVK_Space), "return": UInt32(kVK_Return), "enter": UInt32(kVK_Return), "tab": UInt32(kVK_Tab),
            "escape": UInt32(kVK_Escape), "esc": UInt32(kVK_Escape), "delete": UInt32(kVK_Delete),
            "left": UInt32(kVK_LeftArrow), "right": UInt32(kVK_RightArrow), "up": UInt32(kVK_UpArrow), "down": UInt32(kVK_DownArrow),
            "`": UInt32(kVK_ANSI_Grave), "-": UInt32(kVK_ANSI_Minus), "=": UInt32(kVK_ANSI_Equal), "[": UInt32(kVK_ANSI_LeftBracket),
            "]": UInt32(kVK_ANSI_RightBracket), ";": UInt32(kVK_ANSI_Semicolon), "'": UInt32(kVK_ANSI_Quote), ",": UInt32(kVK_ANSI_Comma),
            ".": UInt32(kVK_ANSI_Period), "/": UInt32(kVK_ANSI_Slash), "\\": UInt32(kVK_ANSI_Backslash),
        ]
        let letters: [(String, Int)] = [("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E), ("f", kVK_ANSI_F),
            ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M),
            ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4), ("5", kVK_ANSI_5),
            ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9)]
        for (s, c) in letters { k[s] = UInt32(c) }
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, c) in fkeys.enumerated() { k["f\(i + 1)"] = UInt32(c) }
        return k
    }()
}

extension JotPanelController {
    static func snapshot(_ view: NSView, to path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
