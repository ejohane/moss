import AppKit
import SwiftUI
import Combine
import QuartzCore
import MossCore

/// The Write editor: one real NSTextView on TextKit 2, centered in a paper column.
/// Owns loading, quiet Markdown restyling, focus dimming, typewriter scrolling, autosave and the [[ picker.
@MainActor
final class EditorController: NSObject, ObservableObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
    static let columnWidth: CGFloat = 660
    static let topPadding: CGFloat = 56
    static let perf = ProcessInfo.processInfo.environment["MOSS_PERF"] == "1"

    @Published private(set) var note: Note?
    @Published private(set) var wordCount = 0
    @Published private(set) var meetingLine: String?

    weak var model: AppModel?
    let session = WriteSession.shared

    let scrollView = NSScrollView()
    let docView = EditorDocumentView()
    let textView: MossTextView
    private let header = NSHostingView(rootView: AnyView(EmptyView()))
    private let backlinks = NSHostingView(rootView: AnyView(EmptyView()))
    let styler = MarkdownStyler()
    private let undo = UndoManager()

    private(set) var noteID: String?
    private var savedBody = ""          // the body as last read from or written to disk
    private var dirty = false
    private var loading = false
    private var saveTimer: Timer?
    private var wordTimer: Timer?
    private var idleTimer: Timer?
    private var saveChain: Task<Void, Never>?
    private var pendingSaves = 0
    var hasPendingSaves: Bool { pendingSaves > 0 }
    private var lastKey = Date.distantPast
    private var mouseMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var relayingOut = false
    private var lastRevision = -1
    private var keyTimes: [Double] = []

    let picker = LinkPickerModel()
    private var pickerPopover: NSPopover?
    private var pickerStart: Int?       // location of the first "[" of "[["

    override init() {
        textView = MossTextView(usingTextLayoutManager: true)
        super.init()
        configure()
    }

    private func configure() {
        let tv = textView
        tv.controller = self
        tv.delegate = self
        tv.textStorage?.delegate = self
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.drawsBackground = false
        tv.insertionPointColor = Theme.NS.moss
        tv.selectedTextAttributes = [.backgroundColor: Theme.NS.lichen]
        tv.typingAttributes = styler.typingAttributes
        tv.defaultParagraphStyle = styler.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        tv.font = styler.body
        tv.textColor = styler.ink
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.postsFrameChangedNotifications = true
        tv.setAccessibilityLabel("Note text")

        docView.controller = self
        docView.addSubview(header)
        docView.addSubview(tv)
        docView.addSubview(backlinks)

        scrollView.documentView = docView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.NS.paper
        scrollView.scrollerStyle = .overlay
        scrollView.contentView.postsFrameChangedNotifications = true

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: tv, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        })
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        })
        observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, (n.object as? NSWindow) === self.textView.window else { return }
                self.flush()
            }
        })
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushBlocking() }
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        })

        session.$focus.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.updateFocus(); self?.relayout(); self?.centerCaret(force: true)
        }.store(in: &cancellables)
        session.$typewriterOverride.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.relayout(); self?.centerCaret(force: true)
        }.store(in: &cancellables)

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel]) { [weak self] e in
            MainActor.assumeIsolated { self?.mouseActivity(e) }
            return e
        }
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
    }

    // MARK: loading

    func show(noteID id: String?, model: AppModel) {
        self.model = model
        if id == noteID { return }
        flush()
        closePicker()
        idleTimer?.invalidate()
        noteID = id
        guard let id, let moss = model.moss, let indexed = moss.index.note(id: id) ?? moss.index.note(path: id),
              let (loaded, _) = moss.vault.loadNote(indexed.path) else {
            note = nil
            setText("", selection: 0)
            return
        }
        let t0 = CACurrentMediaTime()
        let styled = styler.styled(loaded.body)
        let t1 = CACurrentMediaTime()
        note = loaded
        savedBody = loaded.body
        dirty = false
        loading = true
        textView.textStorage?.setAttributedString(styled)
        loading = false
        undo.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.typingAttributes = styler.typingAttributes
        let t2 = CACurrentMediaTime()
        meetingLine = loaded.kind == .meeting ? Self.meetingLine(moss.index.meeting(id: loaded.id)) : nil
        refreshChrome()
        relayout()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        docView.layoutSubtreeIfNeeded()
        textView.displayIfNeeded()
        let t3 = CACurrentMediaTime()
        updateWordCount()
        updateFocus()
        textView.window?.makeFirstResponder(textView)
        if Self.perf {
            print(String(format: "[perf] open %@ chars=%d words=%d style=%.1fms set=%.1fms layout+draw=%.1fms total=%.1fms",
                         loaded.id, (loaded.body as NSString).length, wordCount, (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000, (t3 - t0) * 1000))
            fflush(stdout)
        }
        #if DEBUG
        DebugHooks.afterOpen(self)
        #endif
    }

    private func setText(_ s: String, selection: Int) {
        loading = true
        textView.textStorage?.setAttributedString(styler.styled(s))
        loading = false
        let len = (s as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection, len), length: 0))
        relayout()
        updateWordCount()
    }

    static func meetingLine(_ m: Meeting?) -> String? {
        guard let m else { return nil }
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        var parts = ["\(f.string(from: m.start)), \(Dates.clock(m.start))–\(Dates.clock(m.end))"]
        if !m.attendees.isEmpty { parts.append("with " + m.attendees.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// The vault changed. If we have nothing unsaved and the file differs, take the file's text, keeping the caret close.
    func vaultChanged(revision: Int) {
        guard revision != lastRevision else { return }
        lastRevision = revision
        guard let model, let moss = model.moss, let id = noteID else { return }
        guard let indexed = moss.index.note(id: id) else { return }
        refreshChrome()
        guard !dirty, pendingSaves == 0, let (loaded, _) = moss.vault.loadNote(indexed.path) else { return }
        note = loaded
        guard loaded.body != savedBody else { return }
        savedBody = loaded.body
        if loaded.body == textView.string { return }
        let sel = textView.selectedRange()
        let scroll = scrollView.contentView.bounds.origin
        setText(loaded.body, selection: sel.location)
        undo.removeAllActions()
        scrollView.contentView.scroll(to: scroll)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateFocus()
    }

    // MARK: layout

    var typewriter: Bool { session.typewriter }

    func relayout() {
        guard !relayingOut else { return }
        relayingOut = true
        defer { relayingOut = false }
        let clip = scrollView.contentView.bounds.size
        let W = max(clip.width, 300)
        let col = min(Self.columnWidth, W - 48)
        let colX = floor((W - col) / 2)
        var y = Self.topPadding
        if let line = meetingLine {
            header.rootView = AnyView(MeetingHeader(text: line))
            let h = header.fittingSize.height
            header.frame = NSRect(x: colX, y: y, width: col, height: h)
            header.isHidden = false
            y += h + 18
        } else {
            header.isHidden = true
        }
        if textView.textContainerInset.width != colX { textView.textContainerInset = NSSize(width: colX, height: 0) }
        if textView.frame.origin.y != y || textView.frame.width != W {
            textView.setFrameOrigin(NSPoint(x: 0, y: y))
            textView.setFrameSize(NSSize(width: W, height: textView.frame.height))
        }
        let textBottom = textView.frame.maxY
        var bottom = textBottom + 48
        if !backlinks.isHidden {
            let h = backlinks.fittingSize.height
            backlinks.frame = NSRect(x: colX, y: bottom, width: col, height: h)
            bottom = backlinks.frame.maxY
        }
        let pad = typewriter ? clip.height / 2 : 120
        let height = max(clip.height, bottom + 80, textBottom + pad)
        if docView.frame.size != NSSize(width: W, height: height) { docView.setFrameSize(NSSize(width: W, height: height)) }
    }

    /// Backlinks and the meeting header live in the document, around the text (never in it).
    func refreshChrome() {
        guard let model, let moss = model.moss, let n = note else {
            backlinks.isHidden = true
            return
        }
        let links = Self.backlinks(for: n, moss: moss)
        if links.isEmpty {
            backlinks.isHidden = true
        } else {
            backlinks.rootView = AnyView(BacklinksView(notes: links) { [weak model] id in model?.openNote(id) })
            backlinks.isHidden = false
        }
        relayout()
    }

    static func backlinks(for n: Note, moss: Moss) -> [Note] {
        var out: [Note] = []
        var seen: Set<String> = [n.id]
        let needle = "[[\(n.title.lowercased())]]"
        if !n.title.isEmpty {
            for hit in moss.index.search(n.title, limit: 60) where !seen.contains(hit.note.id) {
                if hit.note.body.lowercased().contains(needle) { out.append(hit.note); seen.insert(hit.note.id) }
            }
        }
        if n.kind == .person || n.kind == .topic, let e = moss.index.entities(kind: n.kind).first(where: { $0.path == n.path }) {
            for other in moss.index.notes(linkedTo: e.id) where !seen.contains(other.id) { out.append(other); seen.insert(other.id) }
        }
        return out
    }

    // MARK: editing

    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard !loading, editedMask.contains(.editedCharacters) else { return }
        if textView.hasMarkedText() { return }   // leave IME composition alone; it restyles on commit
        styler.restyle(textStorage, edited: editedRange)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
        guard !loading, noteID != nil else { return }
        dirty = true
        scheduleSave()
        scheduleWordCount()
        idleTimer?.invalidate()
        updatePicker()
        updateFocus()
        centerCaret()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !loading else { return }
        updateFocus()
        if pickerStart != nil, textView.selectedRange().location < (pickerStart ?? 0) + 2 { closePicker() }
        if let e = NSApp.currentEvent, e.type == .keyDown { centerCaret() }
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard pickerPopover?.isShown == true else { return false }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): picker.move(1); return true
        case #selector(NSResponder.moveUp(_:)): picker.move(-1); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if let item = picker.selected { choose(item); return true }
            closePicker(); return false
        case #selector(NSResponder.cancelOperation(_:)): closePicker(); return true
        default: return false
        }
    }

    /// Called from keyDown: typing hides the chrome.
    func didType() {
        lastKey = Date()
        if let model, !model.focusChromeHidden { model.focusChromeHidden = true }
    }

    func recordKeyLatency(_ ms: Double) {
        guard Self.perf else { return }
        keyTimes.append(ms)
        if keyTimes.count >= 40 {
            let sorted = keyTimes.sorted()
            print(String(format: "[perf] keyDown n=%d p50=%.2fms p95=%.2fms max=%.2fms", sorted.count, sorted[sorted.count / 2],
                         sorted[Int(Double(sorted.count) * 0.95)], sorted.last ?? 0))
            fflush(stdout)
            keyTimes.removeAll()
        }
    }

    private func mouseActivity(_ e: NSEvent) {
        guard let model, model.focusChromeHidden, let window = textView.window, e.window === window else { return }
        let nearTop = e.locationInWindow.y > (window.contentView?.bounds.height ?? 0) - 90
        if nearTop || e.type != .mouseMoved || Date().timeIntervalSince(lastKey) > 0.8 {
            model.focusChromeHidden = false
        }
    }

    // MARK: saving

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    /// Writes the body through `note.edit_body` (as you). Saves are chained so they land in order.
    func flush() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard dirty, let id = noteID, let model else { return }
        let text = textView.string
        dirty = false
        pendingSaves += 1
        if Self.perf { print("[save] flushing \(id) \(text.utf8.count) bytes"); fflush(stdout) }
        let previous = saveChain
        saveChain = Task { @MainActor [weak self] in
            await previous?.value
            let ok = await model.run("note.edit_body", ["id": .string(id), "body": .string(text)]) != nil
            guard let self else { return }
            self.pendingSaves -= 1
            if ok {
                if self.noteID == id { self.savedBody = text }
                self.scheduleIdleSummary(id)
            } else if self.noteID == id {
                self.dirty = true     // keep it and try again shortly (e.g. the index was busy reindexing)
                if Self.perf { print("[save] failed for \(id); retrying"); fflush(stdout) }
                self.saveTimer?.invalidate()
                self.saveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flush() }
                }
            }
        }
    }

    /// On quit there is no run loop left to await, so write synchronously through the core as you.
    func flushBlocking() {
        saveTimer?.invalidate()
        guard dirty, let id = noteID, let moss = model?.moss else { return }
        let text = textView.string
        dirty = false
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            _ = try? await moss.run("note.edit_body", ["id": .string(id), "body": .string(text)], CommandContext(actor: .you))
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2)
    }

    private func scheduleIdleSummary(_ id: String) {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.noteID == id, !self.dirty else { return }
                self.model?.garden("summary-\(id)") { g in _ = await g.summarize(noteID: id) }
            }
        }
    }

    // MARK: words

    private func scheduleWordCount() {
        wordTimer?.invalidate()
        wordTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateWordCount() }
        }
    }

    private func updateWordCount() {
        let c = MossCore.Text.wordCount(textView.string)
        if c != wordCount { wordCount = c }
    }

    // MARK: focus

    /// Dims everything outside the current paragraph or sentence with layout-time rendering attributes.
    /// The text storage (and so the file and undo) is never touched.
    func updateFocus() {
        guard let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage else { return }
        let doc = tlm.documentRange
        tlm.removeRenderingAttribute(.foregroundColor, for: doc)
        defer { textView.needsDisplay = true }
        guard session.focus != .off, let s = textView.textStorage?.mutableString, s.length > 0 else { return }
        let caret = min(textView.selectedRange().location, s.length)
        var focus = s.paragraphRange(for: NSRange(location: caret, length: 0))
        if session.focus == .sentence {
            var found: NSRange?
            s.enumerateSubstrings(in: focus, options: [.bySentences, .substringNotRequired]) { _, r, enclosing, stop in
                if caret >= enclosing.location && caret <= NSMaxRange(enclosing) { found = r; stop.pointee = true }
            }
            if let f = found { focus = f }
        }
        func tr(_ r: NSRange) -> NSTextRange? {
            guard r.length > 0, let a = tcs.location(doc.location, offsetBy: r.location), let b = tcs.location(a, offsetBy: r.length) else { return nil }
            return NSTextRange(location: a, end: b)
        }
        if let before = tr(NSRange(location: 0, length: focus.location)) {
            tlm.addRenderingAttribute(.foregroundColor, value: Theme.NS.dim, for: before)
        }
        if let after = tr(NSRange(location: NSMaxRange(focus), length: s.length - NSMaxRange(focus))) {
            tlm.addRenderingAttribute(.foregroundColor, value: Theme.NS.dim, for: after)
        }
    }

    // MARK: typewriter

    func centerCaret(force: Bool = false) {
        guard typewriter else { return }
        DispatchQueue.main.async { [weak self] in self?.centerCaretNow() }
    }

    private func centerCaretNow() {
        guard let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage else { return }
        let loc = textView.selectedRange().location
        guard let start = tcs.location(tlm.documentRange.location, offsetBy: loc) else { return }
        let caretRange = NSTextRange(location: start)
        tlm.ensureLayout(for: caretRange)
        var rect: CGRect?
        tlm.enumerateTextSegments(in: caretRange, type: .standard, options: []) { _, r, _, _ in rect = r; return false }
        guard let r = rect else { return }
        let y = r.midY + textView.textContainerOrigin.y + textView.frame.minY
        let clip = scrollView.contentView
        let maxY = max(0, docView.frame.height - clip.bounds.height)
        let target = min(max(0, y - clip.bounds.height / 2), maxY)
        if abs(clip.bounds.origin.y - target) < 1 { return }
        clip.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: [[ link picker

    private func updatePicker() {
        guard let s = textView.textStorage?.mutableString else { return }
        let caret = textView.selectedRange().location
        // Find an unclosed "[[" on this line, within reach of the caret.
        var i = caret - 1
        var start: Int?
        let limit = max(0, caret - 80)
        while i >= limit + 1 {
            let c = s.character(at: i)
            if c == 0x0A || c == 0x5D { break }        // newline or ]
            if c == 0x5B, s.character(at: i - 1) == 0x5B { start = i - 1; break }
            i -= 1
        }
        guard let st = start else { closePicker(); return }
        let query = s.substring(with: NSRange(location: st + 2, length: caret - st - 2))
        if pickerStart != st {
            pickerStart = st
            picker.load(model: model, excluding: noteID)
        }
        picker.query = query
        showPicker(at: st)
    }

    private func showPicker(at loc: Int) {
        picker.onChoose = { [weak self] item in self?.choose(item) }
        if pickerPopover == nil {
            let p = NSPopover()
            p.behavior = .applicationDefined
            p.animates = false
            p.contentViewController = NSHostingController(rootView: LinkPickerView(model: picker))
            pickerPopover = p
        }
        guard let p = pickerPopover, !p.isShown, let window = textView.window else { return }
        let screenRect = textView.firstRect(forCharacterRange: NSRange(location: loc, length: 2), actualRange: nil)
        let winRect = window.convertFromScreen(screenRect)
        let rect = textView.convert(winRect, from: nil)
        p.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        window.makeFirstResponder(textView)
    }

    func closePicker() {
        pickerStart = nil
        if pickerPopover?.isShown == true { pickerPopover?.performClose(nil) }
    }

    private func choose(_ item: LinkPickerModel.Item) {
        guard let st = pickerStart else { return }
        let caret = textView.selectedRange().location
        guard caret >= st + 2 else { closePicker(); return }
        var range = NSRange(location: st, length: caret - st)
        // Swallow a "]]" already right after the caret.
        if let s = textView.textStorage?.mutableString, NSMaxRange(range) + 2 <= s.length,
           s.substring(with: NSRange(location: NSMaxRange(range), length: 2)) == "]]" { range.length += 2 }
        closePicker()
        textView.insertText("[[\(item.title)]]", replacementRange: range)
    }
}

/// The NSTextView subclass: only adds keystroke hooks; editing, IME, spelling and undo are native.
final class MossTextView: NSTextView {
    weak var controller: EditorController?

    /// Hosted outside a plain scroll-view document role, TextKit 2 does not always resize its internal content
    /// and rendering views when the text grows, which clips the last lines. Keep them in step with our frame.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            for v in subviews where v.frame.width == newSize.width || v.frame.origin == .zero {
                if v.frame.size != newSize, String(describing: type(of: v)).hasPrefix("_NSText") { v.setFrameSize(newSize) }
            }
            needsLayout = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let t0 = CACurrentMediaTime()
        MainActor.assumeIsolated { controller?.didType() }
        super.keyDown(with: event)
        let ms = (CACurrentMediaTime() - t0) * 1000
        MainActor.assumeIsolated { controller?.recordKeyLatency(ms) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "t" {
            MainActor.assumeIsolated { WriteSession.shared.toggleTypewriter() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Flipped document view holding the header, the text and the backlinks.
final class EditorDocumentView: NSView {
    weak var controller: EditorController?
    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Clicking the paper below the text puts the caret at the end.
        MainActor.assumeIsolated {
            guard let tv = controller?.textView else { return }
            window?.makeFirstResponder(tv)
            let p = convert(event.locationInWindow, from: nil)
            if p.y > tv.frame.maxY { tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)) }
        }
    }
}

/// NSScrollView host for SwiftUI.
struct EditorHost: NSViewRepresentable {
    let controller: EditorController
    func makeNSView(context: Context) -> NSScrollView { controller.scrollView }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

struct MeetingHeader: View {
    var text: String
    var body: some View {
        Text(text).font(Theme.sans(12)).foregroundStyle(Theme.bark)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BacklinksView: View {
    var notes: [Note]
    var open: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Theme.rule).frame(height: 1).padding(.bottom, 10)
            Text("Linked from").font(Theme.sans(12, .medium)).foregroundStyle(Theme.bark)
            ForEach(notes) { n in
                Button { open(n.id) } label: {
                    HStack(spacing: 10) {
                        Text(n.title).font(Theme.mono(14)).foregroundStyle(Theme.ink3).lineLimit(1)
                        Text(n.kind.rawValue).font(Theme.sans(11)).foregroundStyle(Theme.bark)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
