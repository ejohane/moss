import SwiftUI
import MossCore

enum Mode: String, CaseIterable, Identifiable {
    /// today: the home page. jot: a new jot on a blank page. write: a note open in the editor.
    case today = "Today", jot = "Jot", write = "Write"
    var id: String { rawValue }
}

enum LibraryRoute: Hashable {
    case jots, writing, people, topics, activity
    case entity(String)
}

/// App state. Every change goes through `moss.run` so it is checked, logged and undoable like the CLI.
@MainActor
final class AppModel: ObservableObject {
    nonisolated(unsafe) static let defaults = UserDefaults.standard

    @Published var moss: Moss?
    @Published var mode: Mode = .today
    @Published var route: LibraryRoute?
    @Published var openNoteID: String?
    @Published var today: Today?
    @Published var people: [Entity] = []
    @Published var topics: [Entity] = []
    @Published var jotCount = 0
    @Published var toast: Toast?
    @Published var revision = 0           // bumps whenever the vault changes
    @Published var showQuickOpen = false
    @Published var calendarStatus: CalendarSync.Status = .unknown
    @Published var importDrafts: ImportDrafts?
    @Published var aiLabel = "off"
    @Published var focusChromeHidden = false
    /// Zen: the sidebar and top bar go away and Focus dims everything but the current paragraph.
    @Published var zen = false {
        didSet {
            guard zen != oldValue else { return }
            WriteSession.shared.focus = zen ? .paragraph : .off
            if !zen { focusChromeHidden = false }
        }
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var logID: String?
        var byMoss: Bool
    }

    struct ImportDrafts: Identifiable {
        let id = UUID()
        var drafts: [MeetingImport.Draft]
        var via: String
        var day: Date
    }

    /// The clock. MOSS_NOW pins it (for screenshots and demos); otherwise it's the real time.
    static var now: Date {
        if let s = ProcessInfo.processInfo.environment["MOSS_NOW"], let d = Dates.parse(s) { return d }
        return Date()
    }

    var gardener: Gardener?
    private var minuteTimer: Timer?
    private var watcher: FileWatcher?
    private var refreshPending = false
    private var gardenTasks: [String: Task<Void, Never>] = [:]
    let calendar = CalendarSync()

    private var sessionVaultPath: String?
    var vaultPath: String? {
        get { sessionVaultPath ?? Self.defaults.string(forKey: "vaultPath") }
        set { sessionVaultPath = nil; Self.defaults.set(newValue, forKey: "vaultPath") }
    }

    func start() {
        let env = ProcessInfo.processInfo.environment
        if let v = env["MOSS_VAULT"], !v.isEmpty {
            open(URL(fileURLWithPath: (v as NSString).expandingTildeInPath), remember: false)
        } else if let path = vaultPath, FileManager.default.fileExists(atPath: path) { open(URL(fileURLWithPath: path)) }
        // Test and screenshot hooks: MOSS_START_MODE=today|jot|write, MOSS_OPEN_NOTE=<id or path>, MOSS_ROUTE=people|topics|writing|activity|jots
        if let m = env["MOSS_START_MODE"].flatMap({ Mode(rawValue: $0.capitalized) }) { if m == .jot { newJot() } else { mode = m } }
        if env["MOSS_ZEN"] == "1" { zen = true }
        if env["MOSS_JOT_OPEN"] == "1" { inlineJotOpen = true }
        loadPinned()
        if let n = env["MOSS_OPEN_NOTE"], let moss, let note = moss.index.note(id: n) ?? moss.index.note(path: n) { openNote(note.id) }
        switch env["MOSS_ROUTE"] {
        case "people": route = .people
        case "topics": route = .topics
        case "writing": route = .writing
        case "activity": route = .activity
        case "jots": route = .jots
        case let r? where r.hasPrefix("entity:"): route = .entity(String(r.dropFirst(7)))
        default: break
        }
    }

    func open(_ url: URL, remember: Bool = true) {
        do {
            let m = try Moss(root: url)
            moss = m
            if remember { vaultPath = url.path } else { sessionVaultPath = url.path }
            gardener = Gardener(moss: m)
            aiLabel = gardener?.provider?.label ?? "off"
            m.observe { [weak self] _ in Task { @MainActor in self?.scheduleRefresh() } }
            watcher = FileWatcher(root: url) { [weak self] paths in Task { @MainActor in self?.filesChanged(paths) } }
            // Pick up edits made while Moss was closed.
            Task.detached { try? m.index.reindex(); await MainActor.run { self.refresh() } }
            refresh()
            loadPinned()
            minuteTimer?.invalidate()
            let t = Timer(fire: Date().addingTimeInterval(60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)), interval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            minuteTimer = t
            Task { await syncCalendar(); await morningJobs() }
        } catch {
            showToast("Could not open \(url.path): \(error.localizedDescription)")
        }
    }

    // MARK: refresh

    func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    func refresh() {
        guard let moss else { return }
        today = Today.build(moss, now: Self.now)
        people = moss.index.entities(kind: .person)
        topics = moss.index.entities(kind: .topic)
        jotCount = moss.index.count(kind: .jot)
        revision += 1
    }

    private func filesChanged(_ paths: [String]) {
        guard let moss else { return }
        for p in paths where p.hasSuffix(".md") && !p.hasPrefix(".moss") {
            try? moss.index.update(path: p)
        }
        scheduleRefresh()
    }

    private func tick() {
        refresh()
        guard let today else { return }
        // Ten minutes before a meeting, its prep opens (and the gardener writes it if AI is on).
        for row in today.meetings where row.state == .next {
            let mins = row.meeting.start.timeIntervalSinceNow / 60
            if mins <= 10, mins > 0, moss?.vault.sidecar(row.meeting.id).prep == nil {
                garden("prep-\(row.meeting.id)") { g in _ = await g.prep(meetingID: row.meeting.id) }
            }
        }
        if Calendar.current.component(.minute, from: Date()) % 15 == 0 { Task { await syncCalendar() } }
    }

    private func morningJobs() async {
        guard let moss, let gardener, gardener.provider != nil else { return }
        let g = moss.vault.garden()
        if g.resurfaced?.day != Dates.day(Date()) { _ = await gardener.resurface() }
        let weekday = Calendar.current.component(.weekday, from: Date())
        if weekday == 1 || weekday == 2, !(g.lastTidy.map { Calendar.current.isDate($0, equalTo: Date(), toGranularity: .weekOfYear) } ?? false) {
            _ = await gardener.tidy()
        }
        refresh()
    }

    func syncCalendar() async {
        guard let moss else { return }
        calendarStatus = await calendar.sync(moss: moss)
        refresh()
    }

    // MARK: running commands

    @discardableResult
    func run(_ command: String, _ args: JSON = [:], toastOnSuccess: Bool = false) async -> RunOutcome? {
        guard let moss else { return nil }
        do {
            let o = try await moss.run(command, args, CommandContext(actor: .you))
            if toastOnSuccess { showToast(o.result.message, logID: o.entry?.id) }
            refresh()
            return o
        } catch {
            showToast(error.localizedDescription)
            return nil
        }
    }

    func jot(_ text: String) async -> String? {
        guard let o = await run("jot.create", ["text": .string(text)]), let id = o.result.output["id"]?.string else { return nil }
        showToast("Jotted", logID: o.entry?.id)
        garden("tend-\(id)") { g in
            let entries = await g.tend(noteID: id)
            if let first = entries.first {
                await MainActor.run { self.showToast(entries.map(\.summary).joined(separator: " · "), logID: first.id, byMoss: true) }
            }
        }
        return id
    }

    func garden(_ key: String, _ job: @escaping @Sendable (Gardener) async -> Void) {
        guard let gardener, moss?.config.gardener ?? true else { return }
        gardenTasks[key]?.cancel()
        gardenTasks[key] = Task.detached(priority: .utility) {
            await job(gardener)
            await MainActor.run { self.refresh() }
        }
    }

    /// ⌘Z on Today: undo the most recent AI action.
    func undoLastAI() async {
        guard let moss else { return }
        do {
            let e = try await moss.undo(nil, actor: .you, onlyAI: true)
            showToast("Undone: " + e.summary.replacingOccurrences(of: "undid \(e.undoes ?? ""): ", with: ""))
            refresh()
        } catch { showToast("Nothing from Moss to undo") }
    }

    func undo(_ id: String) async {
        guard let moss else { return }
        do {
            _ = try await moss.undo(id, actor: .you)
            showToast("Undone")
            refresh()
        } catch { showToast(error.localizedDescription) }
    }

    func showToast(_ text: String, logID: String? = nil, byMoss: Bool = false) {
        let t = Toast(text: text, logID: logID, byMoss: byMoss)
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.toast == t { self?.toast = nil } }
    }

    // MARK: navigation

    func openNote(_ id: String) {
        openNoteID = id
        route = nil
        mode = .write
    }

    /// A blank page in zen. ⌘Return saves it as a jot.
    func newJot() {
        route = nil
        mode = .jot
        zen = true
    }

    /// Today's inline jot line under "Written today" (the Jot button, ⌘J).
    @Published var inlineJotOpen = false

    func startJot() {
        goToday()
        inlineJotOpen = true
    }

    // MARK: pinned notes (a per-folder preference, never written into the notes)

    @Published var pinned: [String] = []

    private var pinnedKey: String { "pinned:" + (vaultPath ?? "") }

    func loadPinned() {
        if let env = ProcessInfo.processInfo.environment["MOSS_PINNED"], let moss {
            pinned = env.split(separator: ",").compactMap { p in (moss.index.note(path: String(p)) ?? moss.index.note(id: String(p)))?.id }
            return
        }
        pinned = Self.defaults.stringArray(forKey: pinnedKey) ?? []
    }

    func togglePin(_ id: String) {
        if let i = pinned.firstIndex(of: id) { pinned.remove(at: i) } else { pinned.append(id) }
        Self.defaults.set(pinned, forKey: pinnedKey)
    }

    func goToday() {
        route = nil
        mode = .today
        zen = false
    }

    func go(_ r: LibraryRoute) {
        route = r
        zen = false
    }

    func openMeetingNote(_ meetingID: String) {
        openNote(meetingID)
    }

    func newNote(title: String = "Untitled") async {
        if let o = await run("note.create", ["title": .string(title)]), let id = o.result.output["id"]?.string { openNote(id) }
    }

    // MARK: screenshot import

    func importScreenshot(_ data: Data, day: Date = Date()) async {
        guard moss != nil else { return }
        showToast("Reading the screenshot…")
        do {
            let provider = gardener?.provider
            let r = try await Task.detached { try await MeetingImport.drafts(fromImage: data, day: day, provider: provider) }.value
            if r.drafts.isEmpty { showToast("No meetings found in that image"); return }
            importDrafts = ImportDrafts(drafts: r.drafts, via: r.via, day: day)
        } catch { showToast(error.localizedDescription) }
    }

    func commitImport() async {
        guard let d = importDrafts else { return }
        importDrafts = nil
        let args: JSON = ["drafts": .array(d.drafts.map { ["title": .string($0.title), "start": .string(Dates.format($0.start)), "end": .string(Dates.format($0.end)),
                                                           "attendees": .array($0.attendees.map(JSON.string))] })]
        if let o = await run("meeting.import", args) { showToast(o.result.message, logID: o.entry?.id) }
    }
}
