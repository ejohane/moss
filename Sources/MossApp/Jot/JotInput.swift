import AppKit
import SwiftUI
import MossCore

// The one jot line, shared by the floating ⌥Space panel and the field at the top of Jot mode.
// Return saves, ⇧Return adds a line, ⌘Return saves and opens it in Write, Esc cancels.
// Pasting or dropping an image either offers a calendar import or attaches it.

enum JotPerf {
    static let enabled = ProcessInfo.processInfo.environment["MOSS_PERF"] == "1"
    static func log(_ what: String, since start: CFAbsoluteTime) {
        guard enabled else { return }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let line = String(format: "[moss perf] %@ %.1f ms", what, ms)
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}

/// What Moss sees in the line as you type.
struct JotChip: Identifiable, Hashable {
    enum Kind: Hashable { case person, newPerson, topic, newTopic, promise, important, image, importOffer, reading }
    var id: String
    var kind: Kind
    var label: String
    var thumbnail: NSImage?
}

@MainActor
final class JotComposer: ObservableObject {
    struct PendingImport { var data: Data; var count: Int }
    struct Attachment: Identifiable { var id: String; var name: String; var thumbnail: NSImage }

    @Published private(set) var text = ""
    @Published private(set) var chips: [JotChip] = []
    @Published var attachments: [Attachment] = []
    @Published var pendingImport: PendingImport?
    @Published var reading = false
    @Published var textHeight: CGFloat = 26

    weak var model: AppModel?
    weak var textView: JotTextView?
    /// Called after a jot is handed off (panel hides) or cancelled.
    var onFinish: (() -> Void)?
    /// Called when the main window should come forward (⌘Return, calendar import).
    var onOpenMain: (() -> Void)?

    private var submitWhenRead = false
    private var entityCache: [String: Entity?] = [:]
    private var imageTask: Task<Void, Never>?

    init(model: AppModel? = nil) { self.model = model }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: text

    func textDidChange(_ s: String) {
        guard s != text else { return }
        text = s
        recomputeChips()
    }

    func setText(_ s: String) {
        text = s
        if let tv = textView, tv.string != s {
            tv.string = s
            tv.setSelectedRange(NSRange(location: (s as NSString).length, length: 0))
            tv.recomputeHeight()
        }
        recomputeChips()
    }

    func reset() {
        imageTask?.cancel()
        submitWhenRead = false
        attachments = []
        pendingImport = nil
        reading = false
        entityCache = [:]
        setText("")
    }

    /// Clears cached entity lookups (call when the vault changes).
    func invalidateEntities() { entityCache = [:]; recomputeChips() }

    private func entity(_ alias: String, _ kind: NoteKind) -> Entity? {
        let key = "\(kind.rawValue):\(alias)"
        if let hit = entityCache[key] { return hit }
        let e = model?.moss?.index.entity(alias: alias, kind: kind)
        entityCache[key] = e
        return e
    }

    func recomputeChips() {
        var out: [JotChip] = []
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("!") { out.append(JotChip(id: "important", kind: .important, label: "important")) }
        if !Syntax.promiseLines(text).filter({ !$0.isTaskBox }).isEmpty || t.hasPrefix("[]") {
            out.append(JotChip(id: "promise", kind: .promise, label: "→ Promise"))
        }
        for name in Syntax.mentions(text) {
            if let e = entity(name, .person) { out.append(JotChip(id: "p:\(name)", kind: .person, label: "→ \(e.name)")) }
            else { out.append(JotChip(id: "p:\(name)", kind: .newPerson, label: "→ new person \(name.capitalized)")) }
        }
        for name in Syntax.topics(text) {
            if let e = entity(name, .topic) { out.append(JotChip(id: "t:\(name)", kind: .topic, label: "→ \(e.name)")) }
            else { out.append(JotChip(id: "t:\(name)", kind: .newTopic, label: "→ new topic \(name.replacingOccurrences(of: "-", with: " ").capitalized)")) }
        }
        for a in attachments { out.append(JotChip(id: "img:\(a.id)", kind: .image, label: a.name, thumbnail: a.thumbnail)) }
        if reading { out.append(JotChip(id: "reading", kind: .reading, label: "Reading the image…")) }
        if let p = pendingImport {
            out.append(JotChip(id: "import", kind: .importOffer, label: "Import \(p.count) meeting\(p.count == 1 ? "" : "s")? ⏎"))
        }
        if out != chips { chips = out }
    }

    // MARK: actions

    /// Return.
    func submit() {
        // Return while the image is still being read: save as soon as it is attached
        // (or show the import offer if it turned out to be a calendar).
        if reading { submitWhenRead = true; return }
        if let p = pendingImport {
            let extra = text
            finish()
            Task { @MainActor in
                guard let model else { return }
                if !extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = await model.jot(extra) }
                model.mode = .today
                model.route = nil
                onOpenMain?()
                await model.importScreenshot(p.data)
            }
            return
        }
        guard !isEmpty, let model else { return }
        let jot = text
        finish()
        Task { @MainActor in
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = await model.jot(jot)
            JotPerf.log("jot saved (model.jot: jot.create + refresh)", since: t0)
        }
    }

    /// ⌘Return: save, promote to a Write note, open it.
    func submitAndOpen() {
        guard !isEmpty, let model else { return }
        let jot = text
        finish()
        Task { @MainActor in
            guard let id = await model.jot(jot) else { return }
            _ = await model.run("jot.promote", ["id": .string(id)])
            model.route = nil
            model.openNote(id)
            onOpenMain?()
        }
    }

    func cancel() {
        reset()
        onFinish?()
    }

    private func finish() {
        reset()
        onFinish?()
    }

    // MARK: images

    func handleImage(_ raw: Data) {
        guard model?.moss != nil else { return }
        imageTask?.cancel()
        reading = true
        pendingImport = nil
        recomputeChips()
        imageTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (png: Data?, calendarCount: Int?) in
                let png = JotComposer.pngData(raw)
                let lines = (try? MeetingImport.recognize(imageData: png ?? raw)) ?? []
                if MeetingImport.looksLikeCalendar(lines) {
                    return (png, MeetingImport.parse(lines, day: Date()).count)
                }
                return (png, nil)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.reading = false
            let wantsSubmit = self.submitWhenRead
            self.submitWhenRead = false
            if let n = result.calendarCount, n > 0 {
                self.pendingImport = PendingImport(data: result.png ?? raw, count: n)
                self.recomputeChips()
            } else {
                self.attach(png: result.png ?? raw)
                if wantsSubmit { self.submit(); return }
            }
            self.textView?.window?.makeFirstResponder(self.textView)
        }
    }

    private func attach(png: Data) {
        guard let root = model?.moss?.vault.root else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HHmmss"
        let dir = root.appendingPathComponent("jots/attachments", isDirectory: true)
        var name = f.string(from: Date())
        var n = 2
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(name + ".png").path) { name = f.string(from: Date()) + "-\(n)"; n += 1 }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent(name + ".png"), options: .atomic)
        } catch {
            model?.showToast("Could not save the image: \(error.localizedDescription)")
            recomputeChips()
            return
        }
        let thumb = NSImage(data: png) ?? NSImage()
        attachments.append(Attachment(id: name, name: "\(name).png", thumbnail: thumb))
        let line = "![](attachments/\(name).png)"
        setText(text.isEmpty ? line : (text.hasSuffix("\n") ? text + line : text + "\n" + line))
    }

    nonisolated static func pngData(_ data: Data) -> Data? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - The text view

final class JotTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onSubmitAndOpen: (() -> Void)?
    var onCancel: (() -> Void)?
    var onImage: ((Data) -> Void)?
    var onHeight: ((CGFloat) -> Void)?
    var maxHeight: CGFloat = 260
    /// Page mode (new jot in zen): Return is a newline and ⌘Return saves the jot.
    var pageMode = false

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")]
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif"]

    static func make(fontSize: CGFloat) -> JotTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let tv = JotTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 26), textContainer: container)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = .zero
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = Theme.NS.stone
        tv.insertionPointColor = Theme.NS.stone
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: Theme.NS.stone]
        tv.selectedTextAttributes = [.backgroundColor: Theme.NS.lichen, .foregroundColor: Theme.NS.stone]
        tv.registerForDraggedTypes(imageTypes + [.fileURL])
        return tv
    }

    func recomputeHeight() {
        guard let lm = layoutManager, let tc = textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height
        let lineH = lm.defaultLineHeight(for: font ?? .systemFont(ofSize: 20))
        onHeight?(min(max(used, lineH), maxHeight).rounded(.up))
    }

    override func didChangeText() {
        super.didChangeText()
        recomputeHeight()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { DispatchQueue.main.async { [weak self] in self?.recomputeHeight() } }
    }

    // Keys. Handled here (not only via the menu) because the panel is key while another app owns the menu bar.

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76: // return, enter
            if pageMode {
                if mods.contains(.command) { onSubmit?(); return }
                super.keyDown(with: event); return
            }
            if mods.contains(.command) { onSubmitAndOpen?(); return }
            if mods.contains(.shift) || mods.contains(.option) { insertNewlineIgnoringFieldEditor(nil); return }
            if hasMarkedText() { super.keyDown(with: event); return }
            onSubmit?()
        case 53: // escape
            if hasMarkedText() { super.keyDown(with: event); return }
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.keyCode == 36 || event.keyCode == 76 { pageMode ? onSubmit?() : onSubmitAndOpen?(); return true }
        guard mods == .command || mods == [.command, .shift], let c = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch (c, mods.contains(.shift)) {
        case ("v", false): paste(nil); return true
        case ("c", false): copy(nil); return true
        case ("x", false): cut(nil); return true
        case ("a", false): selectAll(nil); return true
        case ("z", false): undoManager?.undo(); return true
        case ("z", true): undoManager?.redo(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // Images

    static func imageData(from pb: NSPasteboard) -> Data? {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], let url = urls.first {
            guard imageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            return try? Data(contentsOf: url)
        }
        for t in imageTypes { if let d = pb.data(forType: t) { return d } }
        return nil
    }

    override func paste(_ sender: Any?) {
        if let d = Self.imageData(from: .general) { onImage?(d); return }
        pasteAsPlainText(sender)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { super.readablePasteboardTypes + Self.imageTypes }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Self.imageData(from: sender.draggingPasteboard) != nil { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Self.imageData(from: sender.draggingPasteboard) != nil { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let d = Self.imageData(from: sender.draggingPasteboard) { onImage?(d); return true }
        return super.performDragOperation(sender)
    }
}

/// SwiftUI wrapper. The NSTextView owns the text; the composer mirrors it.
struct JotInput: NSViewRepresentable {
    @ObservedObject var composer: JotComposer
    var fontSize: CGFloat = 20
    var autofocus = false
    /// Page mode: IBM Plex Mono like Write, Return makes a new line, ⌘Return saves, no height cap.
    var page = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        let tv = JotTextView.make(fontSize: fontSize)
        if page {
            tv.pageMode = true
            tv.maxHeight = .greatestFiniteMagnitude
            let para = NSMutableParagraphStyle()
            para.lineHeightMultiple = 1.5
            let f = Theme.monoNS(fontSize)
            tv.font = f
            tv.defaultParagraphStyle = para
            tv.typingAttributes = [.font: f, .foregroundColor: Theme.NS.stone, .paragraphStyle: para]
            tv.insertionPointColor = Theme.NS.moss
            tv.isContinuousSpellCheckingEnabled = true
        }
        tv.delegate = context.coordinator
        tv.string = composer.text
        let c = composer
        tv.onSubmit = { [weak c] in c?.submit() }
        tv.onSubmitAndOpen = { [weak c] in c?.submitAndOpen() }
        tv.onCancel = { [weak c] in c?.cancel() }
        tv.onImage = { [weak c] d in c?.handleImage(d) }
        tv.onHeight = { [weak c] h in if c?.textHeight != h { c?.textHeight = h } }
        scroll.documentView = tv
        composer.textView = tv
        if autofocus { DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? JotTextView else { return }
        if composer.textView !== tv { composer.textView = tv }
        if tv.string != composer.text { tv.string = composer.text; tv.recomputeHeight() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(composer: composer) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let composer: JotComposer
        init(composer: JotComposer) { self.composer = composer }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let s = tv.string
            MainActor.assumeIsolated { composer.textDidChange(s) }
        }
    }
}

/// The small chips under the line: what Moss sees.
struct JotChipsRow: View {
    var chips: [JotChip]
    var body: some View {
        if !chips.isEmpty {
            JotFlow(spacing: 6) {
                ForEach(chips) { chip in JotChipView(chip: chip) }
            }
        }
    }
}

struct JotChipView: View {
    var chip: JotChip
    var body: some View {
        HStack(spacing: 5) {
            if let img = chip.thumbnail {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
            }
            Text(chip.label).font(Theme.sans(12, chip.kind == .importOffer ? .semibold : .regular)).lineLimit(1)
        }
        .foregroundStyle(chip.kind == .reading ? Theme.bark : Theme.moss)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(chip.kind == .reading ? Theme.rule : Theme.lichen))
    }
}

/// A simple wrapping row.
struct JotFlow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

/// "option+space" → "⌥Space".
enum JotHotkeyLabel {
    static func pretty(_ s: String) -> String {
        var out = ""
        var key = ""
        for part in s.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "control", "ctrl": out += "⌃"
            case "option", "opt", "alt": out += "⌥"
            case "shift": out += "⇧"
            case "command", "cmd": out += "⌘"
            case "space": key = "Space"
            case "return", "enter": key = "Return"
            default: key = part.count == 1 ? part.uppercased() : part.capitalized
            }
        }
        return out + key
    }
}
