#if DEBUG
import AppKit
import MossCore
import QuartzCore

private extension String { func repeated(_ n: Int) -> String { String(repeating: self, count: n) } }

/// Debug-only hooks for screenshots and save-path checks. Never compiled into release builds.
///   MOSS_WRITE_FOCUS=paragraph|sentence   start with Focus on
///   MOSS_WRITE_CARET=<utf16 offset>        put the caret there after opening
///   MOSS_WRITE_SELFTEST=1                  type, autosave, compare the file with the editor byte for byte, then undo and compare again
@MainActor
enum DebugHooks {
    private static var ran = false

    static func afterOpen(_ c: EditorController) {
        guard !ran else { return }
        ran = true
        let env = ProcessInfo.processInfo.environment
        if let f = env["MOSS_WRITE_FOCUS"], let focus = WriteSession.Focus(rawValue: f.capitalized) {
            WriteSession.shared.focus = focus
        }
        if let s = env["MOSS_WRITE_CARET"], let off = Int(s) {
            let len = (c.textView.string as NSString).length
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                c.textView.window?.makeFirstResponder(c.textView)
                c.textView.setSelectedRange(NSRange(location: min(off, len), length: 0))
                c.textView.scrollRangeToVisible(NSRange(location: min(off, len), length: 0))
                c.updateFocus()
                c.centerCaret(force: true)
                if env["MOSS_WRITE_SCROLL"] == "end" {
                    let clip = c.scrollView.contentView
                    clip.scroll(to: NSPoint(x: 0, y: max(0, c.docView.frame.height - clip.bounds.height)))
                    c.scrollView.reflectScrolledClipView(clip)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { dumpGeometry(c) }
            }
        }
        if env["MOSS_WRITE_SELFTEST"] == "1" { selfTest(c) }
        if env["MOSS_WRITE_TYPEBENCH"] == "1" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { typeBench(c) } }
        if let path = env["MOSS_WRITE_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { snapshot(c.textView.window, to: path) }
        }
    }

    static func listAppeared() {
        guard let path = ProcessInfo.processInfo.environment["MOSS_WRITE_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { snapshot(NSApp.windows.first { $0.isVisible && $0.frame.width > 800 }, to: path) }
    }

    /// Renders our own window into a PNG (screen capture of other apps needs a permission we may not have).
    static func snapshot(_ window: NSWindow?, to path: String) {
        if let w = window, let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming]) {
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("[snapshot] (window server) \(path)"); fflush(stdout)
            return
        }
        guard let view = window?.contentView?.superview ?? window?.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("[snapshot] \(path)"); fflush(stdout)
    }

    static func key(_ tv: NSTextView, _ chars: String, code: UInt16 = 0) {
        guard let w = tv.window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: w.windowNumber, context: nil, characters: chars,
                                                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        tv.keyDown(with: e)
    }

    /// Sends real keyDown events through the text view in the middle of the note, timing keyDown + layout + display per key.
    private static func typeBench(_ c: EditorController) {
        let tv = c.textView
        tv.window?.makeFirstResponder(tv)
        let mid = (tv.string as NSString).length / 2
        tv.setSelectedRange(NSRange(location: mid, length: 0))
        var times: [Double] = []
        for ch in "The quick **brown** fox writes `code` and _thinks_ slowly. ".repeated(3) {
            let t0 = CACurrentMediaTime()
            key(tv, String(ch))
            c.docView.layoutSubtreeIfNeeded()
            tv.displayIfNeeded()
            times.append((CACurrentMediaTime() - t0) * 1000)
        }
        times.sort()
        print(String(format: "[bench] keystroke+layout+display n=%d p50=%.2fms p95=%.2fms max=%.2fms (doc %d chars)", times.count, times[times.count / 2],
                     times[Int(Double(times.count) * 0.95)], times.last ?? 0, (tv.string as NSString).length))
        // [[ picker: type, inspect, choose with Return.
        for ch in "\n\nSee [[Dan" { key(tv, String(ch)) }
        let shown = c.picker.items.map(\.title)
        print("[bench] picker after '[[Dan': \(shown)")
        key(tv, "\r", code: 36)
        let s = tv.string as NSString
        let tail = s.substring(from: max(0, s.length - 30))
        print("[bench] after Return: ...\(tail.debugDescription)")
        fflush(stdout)
    }

    static func dumpGeometry(_ c: EditorController) {
        let tv = c.textView
        guard let tlm = tv.textLayoutManager else { return }
        print("[geom] tv.frame=\(tv.frame) doc=\(c.docView.frame) clip=\(c.scrollView.contentView.bounds) usage=\(tlm.usageBoundsForTextContainer) visible=\(tv.visibleRect)")
        var frags: [String] = []
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { f in
            frags.append("\(f.layoutFragmentFrame.origin.y)/\(f.layoutFragmentFrame.height) state=\(f.state.rawValue)")
            return frags.count < 6
        }
        func dump(_ v: NSView, _ d: Int) { print("[geom] " + String(repeating: "  ", count: d) + "\(type(of: v)) \(v.frame)"); if d < 2 { for sv in v.subviews.prefix(4) { dump(sv, d + 1) } } }
        dump(tv, 0)
        print("[geom] last fragments: \(frags)")
        if let vp = tlm.textViewportLayoutController.viewportRange, let tcs = tv.textContentStorage {
            print("[geom] viewport range: \(tcs.offset(from: tlm.documentRange.location, to: vp.location))..<\(tcs.offset(from: tlm.documentRange.location, to: vp.endLocation)) of \((tv.string as NSString).length)")
        }
        fflush(stdout)
    }

    private static func diskBody(_ c: EditorController) -> String? {
        guard let moss = c.model?.moss, let id = c.noteID, let n = moss.index.note(id: id) else { return nil }
        return moss.vault.loadNote(n.path)?.0.body
    }

    private static func selfTest(_ c: EditorController) {
        let tv = c.textView
        let original = tv.string
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            tv.window?.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            // Goes through the same path as typing: shouldChangeText, undo registration, restyle, autosave.
            for ch in "\n\nSelf-test: typed **here** with a [[Dana Okafor]] link — ünïcödé ✓." {
                tv.insertText(String(ch), replacementRange: tv.selectedRange())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let editor = tv.string
                let disk = diskBody(c)
                print("[selftest] after typing: editor==disk \(disk == editor) (editor \(editor.utf8.count) bytes, disk \(disk?.utf8.count ?? -1) bytes)")
                tv.undoManager?.undo()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let disk2 = diskBody(c)
                    print("[selftest] after undo: editor==original \(tv.string == original) editor==disk \(disk2 == tv.string)")
                    fflush(stdout)
                }
            }
        }
    }
}
#endif
