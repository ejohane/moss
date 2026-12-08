import SwiftUI
import MossCore

/// Today, quiet: the date, today's meetings as a row of cards, then what you wrote today and what you owe.
/// Almost no words: single-word labels, one typeface in two weights, color only in small icons.
struct TodayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                if let t = model.today {
                    let width = min(1000, geo.size.width - 96)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Self.dayTitle(t.date)).font(Theme.sans(28, .medium)).tracking(-0.56)
                            .padding(.bottom, 28)
                            .accessibilityIdentifier("today-title")
                        if !t.meetings.isEmpty {
                            MeetingStrip(rows: t.meetings, width: width)
                                .padding(.bottom, 40)
                        }
                        HStack(alignment: .top, spacing: 64) {
                            WrittenToday(day: t.date).frame(maxWidth: .infinity, alignment: .leading)
                            ToDoList(today: t).frame(width: 260, alignment: .leading)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.top, 44).padding(.bottom, 60)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .font(Theme.sans(14))
        .monospacedDigit()
    }

    static func dayTitle(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEEE, MMMM d"
        return f.string(from: d)
    }
}

// MARK: - Meeting cards

struct MeetingStrip: View {
    var rows: [Today.MeetingRow]
    var width: CGFloat

    static let colors: [Color] = [Theme.pink, Theme.moss, Theme.blue, Theme.orange]

    var body: some View {
        let cardWidth = (width - 32 - 14 * 3) / 4
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                    MeetingCard(row: r, color: Self.colors[i % Self.colors.count]).frame(width: cardWidth)
                }
            }
            .padding(16)
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.well))
    }
}

struct MeetingCard: View {
    @EnvironmentObject var model: AppModel
    var row: Today.MeetingRow
    var color: Color
    @State private var hover = false

    var body: some View {
        Button { model.openMeetingNote(row.meeting.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    CalendarGlyph(color: color)
                    Spacer()
                    badge
                }
                Text(row.meeting.title).font(Theme.sans(15, .medium)).lineSpacing(2).lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 12)
                Text(Today.clock(row.meeting.start)).font(Theme.sans(12)).foregroundStyle(Theme.bark).padding(.top, 3)
                Text(bodyText).font(Theme.sans(12)).foregroundStyle(Theme.ink2).lineSpacing(4)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 12)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 16, leading: 16, bottom: 0, trailing: 16))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 176, alignment: .top)
            .clipped()
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.paper)
                .shadow(color: .black.opacity(0.03), radius: 1, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(hover ? Theme.border : Theme.cardRing))
            .opacity(row.state == .done ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(row.meeting.hasNotes ? "Open the meeting note" : "Start a meeting note")
        .accessibilityIdentifier("meeting-\(row.meeting.title)")
    }

    @ViewBuilder var badge: some View {
        if row.meeting.hasNotes {
            HStack(spacing: 4) {
                Image(systemName: "doc").font(.system(size: 10))
                Text("note")
            }
            .font(Theme.sans(12)).foregroundStyle(Theme.bark)
        } else if row.state == .next || row.state == .now {
            Text(row.state == .now ? "now" : row.status.replacingOccurrences(of: " min", with: "m"))
                .font(Theme.sans(12)).foregroundStyle(Theme.moss)
        }
    }

    /// The meeting note if you took one; otherwise what you last noted about it; otherwise who is coming.
    var bodyText: String {
        if row.meeting.hasNotes, let n = model.moss?.index.note(id: row.meeting.id) {
            let t = Self.flatten(n.body)
            if !t.isEmpty { return t }
        }
        if let m = row.memory, m.hasPrefix("Last noted"), let r = m.range(of: ": ") { return String(m[r.upperBound...]) }
        return row.people.map(\.name).joined(separator: ", ")
    }

    static func flatten(_ body: String) -> String {
        body.split(separator: "\n").map { line -> String in
            var t = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- [ ] ", "- [x] ", "[] ", "[ ] ", "- ", "* ", "> ", "# ", "## ", "### "] where t.hasPrefix(marker) { t.removeFirst(marker.count) }
            return t
        }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }
}

struct CalendarGlyph: View {
    var color: Color
    var size: CGFloat = 15
    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: size * 0.17).stroke(color, lineWidth: 1.5)
            Rectangle().fill(color).frame(height: 1.5).padding(.top, size * 0.23)
        }
        .frame(width: size * 0.73, height: size * 0.7)
        .frame(width: size, height: size)
    }
}

// MARK: - Written today

struct WrittenToday: View {
    @EnvironmentObject var model: AppModel
    var day: Date
    @State private var draft = ""
    @FocusState private var jotFocused: Bool

    struct Item: Identifiable {
        var id: String
        var kind: NoteKind
        var text: String
        var time: Date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Written today").font(Theme.sans(15, .medium)).padding(.bottom, 10)
            if model.inlineJotOpen {
                HStack(spacing: 12) {
                    icon(.jot)
                    TextField("", text: $draft, prompt: Text("Jot something").foregroundStyle(Theme.syntax))
                        .textFieldStyle(.plain)
                        .focused($jotFocused)
                        .onSubmit(save)
                        .onExitCommand { draft = ""; model.inlineJotOpen = false }
                        .accessibilityIdentifier("jot-field")
                }
                .padding(.vertical, 8)
                .onAppear {
                    DispatchQueue.main.async { jotFocused = true }
                    #if DEBUG
                    // MOSS_INLINE_JOT="text": type it into the inline jot line and press Return (screenshot and test hook).
                    if let t = ProcessInfo.processInfo.environment["MOSS_INLINE_JOT"] {
                        draft = t
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { save() }
                    }
                    #endif
                }
            }
            ForEach(items) { item in
                Button { model.openNote(item.id) } label: {
                    HStack(spacing: 12) {
                        icon(item.kind)
                        Text(item.text).fontWeight(item.kind == .jot ? .regular : .medium)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(Today.clock(item.time)).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onChange(of: model.inlineJotOpen) { _, open in if open { jotFocused = true } }
    }

    func save() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        model.inlineJotOpen = false
        guard !t.isEmpty else { return }
        Task { _ = await model.jot(t) }
    }

    @ViewBuilder func icon(_ kind: NoteKind) -> some View {
        Group {
            switch kind {
            case .jot: Circle().fill(Theme.orange).frame(width: 6, height: 6)
            case .meeting: CalendarGlyph(color: Theme.moss, size: 14)
            default: Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(Theme.blue)
            }
        }
        .frame(width: 16)
    }

    /// Every note created or changed today and every jot, newest first.
    var items: [Item] {
        _ = model.revision
        guard let idx = model.moss?.index else { return [] }
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        func inDay(_ d: Date) -> Bool { d >= start && d < end }
        return idx.notes(sortBy: "modified", limit: 2000)
            .filter { [.jot, .note, .meeting].contains($0.kind) && (inDay($0.created) || inDay($0.modified)) }
            // A meeting counts once you have written in it; the calendar entry alone is not writing.
            .filter { $0.kind != .meeting || !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { n -> Item in
                let time = inDay(n.modified) && n.kind != .jot ? n.modified : n.created
                var text = n.kind == .jot ? MeetingCard.flatten(n.body) : n.title
                for marker in ["[] ", "[ ] ", "[x] "] where text.hasPrefix(marker) { text.removeFirst(marker.count) }
                return Item(id: n.id, kind: n.kind, text: text.isEmpty ? n.title : text, time: time)
            }
            .sorted { $0.time > $1.time }
    }
}

// MARK: - To do

struct ToDoList: View {
    @EnvironmentObject var model: AppModel
    var today: Today

    struct Item: Identifiable { var id: String { p.id }; var p: Promise; var done: Bool }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("To do").font(Theme.sans(15, .medium)).padding(.bottom, 10)
            ForEach(items) { item in
                Button {
                    Task { await model.run(item.done ? "promise.reopen" : "promise.done", ["id": .string(item.p.id)], toastOnSuccess: true) }
                } label: {
                    HStack(spacing: 10) {
                        Circle().strokeBorder(item.done ? Theme.moss : Theme.ring, lineWidth: 1.5)
                            .background(Circle().fill(item.done ? Theme.moss : Color.clear))
                            .frame(width: 14, height: 14)
                        Text(Self.clean(item.p.text))
                            .foregroundStyle(item.done ? Theme.syntax : Theme.stone)
                            .strikethrough(item.done)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(when(item.p)).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Open note") { model.openNote(item.p.noteID) }
                    Button("Snooze") { Task { await model.run("promise.snooze", ["id": .string(item.p.id)], toastOnSuccess: true) } }
                }
            }
        }
    }

    var items: [Item] {
        _ = model.revision
        let open = today.promises.flatMap(\.items).filter { $0.status != .suggested }
        let start = Calendar.current.startOfDay(for: today.date)
        let done = (model.moss?.index.promises(status: [.done]) ?? []).filter { ($0.completed ?? .distantPast) >= start }
        return open.map { Item(p: $0, done: false) } + done.map { Item(p: $0, done: true) }
    }

    func when(_ p: Promise) -> String {
        let cal = Calendar.current
        let start = cal.startOfDay(for: today.date)
        guard let due = p.due else { return Today.bucket(for: p, now: today.now) == .today ? "Today" : "" }
        if due < cal.date(byAdding: .day, value: 1, to: start)! { return "Today" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = due < cal.date(byAdding: .day, value: 7, to: start)! ? "EEE" : "MMM d"
        return f.string(from: due)
    }

    /// Display only: drop the checkbox, #tags and @ signs. The file is untouched.
    static func clean(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespaces)
        for marker in ["- [ ] ", "- [x] ", "[] ", "[ ] ", "- "] where t.hasPrefix(marker) { t.removeFirst(marker.count) }
        let words = t.split(separator: " ").filter { !$0.hasPrefix("#") }.map { w -> String in
            w.hasPrefix("@") ? String(w.dropFirst()).capitalized : String(w)
        }
        let out = words.joined(separator: " ")
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}

extension Today {
    static func clock(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm"
        return f.string(from: d)
    }
}

// MARK: - Meetings

struct MeetingsSection: View {
    @EnvironmentObject var model: AppModel
    var today: Today

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: "meetings")
                Spacer()
                if today.meetings.isEmpty == false || true {
                    Button("import screenshot") { NSApp.sendAction(#selector(AppDelegate.importScreenshot), to: nil, from: nil) }
                        .buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                        .help("Drop a screenshot of your Outlook or Teams day anywhere on this page")
                }
            }
            if today.meetings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No meetings today.").font(Theme.sans(15))
                    Text(calendarHint).font(Theme.sans(13)).foregroundStyle(Theme.bark)
                }
                .padding(.vertical, 13)
                .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(today.meetings) { row in MeetingRowView(row: row, inProgress: today.inProgress) }
            }
        }
    }

    var calendarHint: String {
        switch model.calendarStatus {
        case .denied: return "Calendar access is off. Drop a screenshot of your day here, or turn it on in Settings."
        case .off: return "Drop a screenshot of your calendar here, or connect Apple Calendar in Settings."
        default: return "Drop a screenshot of your calendar here to fill in the day."
        }
    }
}

struct MeetingRowView: View {
    @EnvironmentObject var model: AppModel
    var row: Today.MeetingRow
    var inProgress: [Today.InProgress]
    @FocusState private var focused: Bool

    var isNext: Bool { row.state == .next || row.state == .now }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(Today.clock(row.meeting.start))
                .font(Theme.sans(13, isNext ? .semibold : .regular))
                .foregroundStyle(isNext ? Theme.moss : Theme.bark)
                .frame(width: 60, alignment: .leading)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.meeting.title).font(Theme.sans(isNext ? 18 : 15, .semibold))
                    Spacer()
                    Text(row.status).font(Theme.sans(12)).foregroundStyle(row.state == .now ? Theme.moss : Theme.bark)
                }
                if let memory = row.memory {
                    MossText(text: memory, size: 14, reason: row.memoryIsAI ? "Meeting prep, written 10 minutes before" : "Moss put this together from your notes")
                        .padding(.top, 5)
                }
                if isNext { prep.padding(.top, 14) }
            }
        }
        .padding(.vertical, isNext ? 20 : 13)
        .opacity(row.state == .done ? 0.45 : 1)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .background(focused ? Theme.lichen.opacity(0.35) : .clear)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.return) { model.openMeetingNote(row.meeting.id); return .handled }
        .onTapGesture(count: 2) { model.openMeetingNote(row.meeting.id) }
        .contextMenu {
            Button("Open notes") { model.openMeetingNote(row.meeting.id) }
            Button("Delete meeting") { Task { await model.run("meeting.delete", ["id": .string(row.meeting.id)], toastOnSuccess: true) } }
        }
        .accessibilityIdentifier("meeting-\(row.meeting.title)")
    }

    @ViewBuilder var prep: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !row.people.isEmpty {
                Text(row.people.map(\.name).joined(separator: ", ")).font(Theme.sans(12)).foregroundStyle(Theme.bark).padding(.bottom, 10)
            }
            if !row.raise.isEmpty {
                Text("you wanted to raise").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                ForEach(row.raise) { j in
                    (Text(j.text) + Text("  (your jot, \(Today.clock(j.time)))").foregroundColor(Theme.bark))
                        .font(Theme.sans(14.5)).lineSpacing(4).padding(.top, 6)
                }
            }
            if !row.openPromises.isEmpty {
                Text("open between you").font(Theme.sans(12)).foregroundStyle(Theme.bark).padding(.top, row.raise.isEmpty ? 0 : 12)
                ForEach(row.openPromises) { p in PromiseRow(p: p, compact: true).padding(.top, 6) }
            }
            HStack(spacing: 10) {
                Button(row.meeting.hasNotes ? "Open notes" : "Start notes") { model.openMeetingNote(row.meeting.id) }
                    .buttonStyle(QuietButton(filled: true))
                if let doc = relatedDoc {
                    Button("Open \(doc.title.lowercased().contains("design") ? "design doc" : doc.title)") { model.openNote(doc.id) }.buttonStyle(QuietButton())
                }
            }
            .padding(.top, 14)
        }
    }

    var relatedDoc: Today.InProgress? {
        inProgress.first { $0.detail.contains("at \(Today.clock(row.meeting.start))") }
    }
}

// MARK: - Jots today

struct JotsTodaySection: View {
    @EnvironmentObject var model: AppModel
    var jots: [Today.JotRef]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(text: "jots today")
                Spacer()
                Button("all jots") { model.go(.jots) }.buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.bark)
            }
            if jots.isEmpty {
                Text("Nothing yet. Type below, or press ⌥Space from any app.").font(Theme.sans(14)).foregroundStyle(Theme.bark)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(jots) { j in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(Today.clock(j.time)).font(Theme.sans(12)).foregroundStyle(Theme.bark).frame(width: 60, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(j.text).font(Theme.sans(15)).lineSpacing(3)
                                .foregroundStyle(j.author == .you ? Theme.stone : Theme.moss)
                            let ai = j.filed.filter { $0.origin == .moss && $0.status == .suggested }
                            if !ai.isEmpty {
                                HStack(spacing: 8) {
                                    ForEach(ai, id: \.label) { f in FiledChip(jotID: j.id, filed: f) }
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.openNote(j.id) }
                }
            }
        }
    }
}

struct FiledChip: View {
    @EnvironmentObject var model: AppModel
    var jotID: String
    var filed: Today.Filed
    @State private var hover = false

    var body: some View {
        Text("→ " + filed.label)
            .font(Theme.sans(12)).foregroundStyle(Theme.moss)
            .onHover { hover = $0 }
            .popover(isPresented: $hover, arrowEdge: .bottom) {
                WhyPopover(reason: filed.reason.map { "Moss linked this because it \($0)." },
                           onUndo: { if let e = filed.entityID { Task { await model.run("link.dismiss", ["note": .string(jotID), "to": .string(e)]) } } },
                           onNotLikeThis: { if let e = filed.entityID { Task { await model.run("link.dismiss", ["note": .string(jotID), "to": .string(e)], toastOnSuccess: true) } } })
            }
            .onTapGesture { if let e = filed.entityID { Task { await model.run("link.accept", ["note": .string(jotID), "to": .string(e)], toastOnSuccess: true) } } }
            .help("Click to keep this link")
    }
}

// MARK: - Promises

struct PromisesSection: View {
    var groups: [Today.PromiseGroup]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "promises").padding(.bottom, 12)
            if groups.allSatisfy({ $0.items.isEmpty }) {
                Text("Nothing owed. Start a jot with [] to make a promise.").font(Theme.sans(14)).foregroundStyle(Theme.bark)
            }
            ForEach(groups.filter { !$0.items.isEmpty }, id: \.name) { g in
                VStack(alignment: .leading, spacing: 7) {
                    Text(g.name).font(Theme.sans(12)).foregroundStyle(g.name == "before you go" ? Theme.moss : Theme.bark)
                    ForEach(g.items) { p in PromiseRow(p: p) }
                }
                .padding(.bottom, 14)
            }
        }
    }
}

struct PromiseRow: View {
    @EnvironmentObject var model: AppModel
    var p: Promise
    var compact = false
    @FocusState private var focused: Bool
    @State private var hover = false

    var done: Bool { p.status == .done }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(done ? "✓" : "○").foregroundStyle(p.status == .suggested ? Theme.moss : Theme.bark)
            (Text(p.text).foregroundColor(p.origin == .you ? Theme.stone : Theme.moss)
             + Text(p.status == .suggested ? " · new" : "").foregroundColor(Theme.moss).font(Theme.sans(12)))
                .strikethrough(done, color: Theme.bark)
                .opacity(done ? 0.4 : 1)
                .lineSpacing(2)
            Spacer(minLength: 0)
            if hover && !done {
                Button("snooze") { Task { await model.run("promise.snooze", ["id": .string(p.id)], toastOnSuccess: true) } }
                    .buttonStyle(.plain).font(Theme.sans(11)).foregroundStyle(Theme.bark)
                if p.status == .suggested {
                    Button("not one") { Task { await model.run("promise.dismiss", ["id": .string(p.id)], toastOnSuccess: true) } }
                        .buttonStyle(.plain).font(Theme.sans(11)).foregroundStyle(Theme.bark)
                }
            }
        }
        .font(Theme.sans(compact ? 14 : 14.5))
        .padding(.vertical, 1)
        .background(focused ? Theme.lichen.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onHover { hover = $0 }
        .onTapGesture { toggle() }
        .onKeyPress(.space, phases: .down) { press in
            if press.modifiers.contains(.option) { Task { await model.run("promise.snooze", ["id": .string(p.id)], toastOnSuccess: true) } }
            else { toggle() }
            return .handled
        }
        .help(p.status == .suggested ? "Moss noticed this. Click or Space to confirm it's done; hover to dismiss." : "Space marks it done, ⌥Space snoozes it to tomorrow")
        .accessibilityIdentifier("promise-\(p.id)")
    }

    func toggle() {
        Task { await model.run(done ? "promise.reopen" : "promise.done", ["id": .string(p.id)], toastOnSuccess: true) }
    }
}

// MARK: - In progress, resurfaced

struct InProgressSection: View {
    @EnvironmentObject var model: AppModel
    var items: [Today.InProgress]
    var meetings: [Today.MeetingRow]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "in progress")
            ForEach(items) { i in
                Button { model.openNote(i.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.title).font(Theme.sans(14.5, .semibold)).multilineTextAlignment(.leading)
                        Text(i.detail).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                        if let s = i.summary { Text(s).font(Theme.sans(12)).foregroundStyle(Theme.moss).lineLimit(2).padding(.top, 2) }
                    }
                }.buttonStyle(.plain)
            }
        }
    }
}

struct ResurfacedSection: View {
    @EnvironmentObject var model: AppModel
    var r: Today.Resurfaced
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: r.label).padding(.bottom, 12)
            Button { model.openNote(r.note.id) } label: {
                Text("“\(r.quote)”").font(Theme.sans(15)).lineSpacing(4).multilineTextAlignment(.leading).padding(.bottom, 8)
            }.buttonStyle(.plain)
            MossText(text: r.reason, size: 13, reason: r.byAI ? "Picked this morning from your older notes" : "An older note about someone or something on today's agenda",
                     onUndo: r.byAI ? { Task { await model.undoLastAI() } } : nil)
        }
    }
}

// MARK: - Command line

/// Type to jot. `?` to ask (coming soon). `/` to run a command, with fuzzy completion.
struct CommandBar: View {
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    var kind: String { text.hasPrefix("?") ? "ask" : text.hasPrefix("/") ? "cmd" : "jot" }
    var hint: String {
        switch kind {
        case "ask": return "Ask is coming soon"
        case "cmd": return "⏎ run · undo with ⌘Z"
        default: return "⏎ saves to today, as typed"
        }
    }

    var completions: [CommandSpec] {
        guard kind == "cmd", let moss = model.moss else { return [] }
        let q = String(text.dropFirst()).split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        let specs = moss.specs.filter { !$0.hidden && $0.actors.contains(.you) }
        if q.isEmpty { return Array(specs.prefix(8)) }
        return specs.compactMap { s -> (CommandSpec, Int)? in
            let score = Fuzzy.score(q.replacingOccurrences(of: " ", with: "."), s.name)
            return score > 0 ? (s, score) : nil
        }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !completions.isEmpty && !text.contains(" ") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(completions.enumerated()), id: \.element.name) { i, s in
                        HStack(spacing: 12) {
                            Text("/" + s.name).font(Theme.mono(12.5)).foregroundStyle(i == selected ? Theme.stone : Theme.ink2)
                            Text(s.summary).font(Theme.sans(12)).foregroundStyle(Theme.bark).lineLimit(1)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(i == selected ? Theme.lichen : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .onTapGesture { text = "/" + s.name + " "; focused = true }
                    }
                }
                .padding(.bottom, 10)
            }
            HStack(spacing: 14) {
                Text("\(kind) >").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.moss).frame(width: 60, alignment: .leading)
                TextField("", text: $text, prompt: Text("type to jot · ? to ask · / for commands").foregroundStyle(Theme.bark.opacity(0.75)))
                    .textFieldStyle(.plain)
                    .tint(Theme.moss)
                    .font(Theme.sans(15))
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.tab) {
                        if let s = completions[safe: selected] { text = "/" + s.name + " " }
                        return .handled
                    }
                    .onKeyPress(.downArrow) { selected = min(selected + 1, max(completions.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                    .onChange(of: text) { selected = 0 }
                    .accessibilityIdentifier("command-line")
                Text(hint).font(Theme.sans(12)).foregroundStyle(Theme.bark)
            }
            .padding(.top, 16)
            .overlay(alignment: .top) { Theme.rule.frame(height: 1) }
        }
        .onAppear { focused = true }
    }

    func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        switch kind {
        case "ask":
            model.showToast("Ask is coming soon. For now: /search \(t.dropFirst())")
        case "cmd":
            var line = String(t.dropFirst())
            if !line.contains(" "), let s = completions[safe: selected], s.args.allSatisfy({ !$0.required }) || line != s.name { line = s.name }
            Task { await runSlash(line) }
        default:
            Task { _ = await model.jot(t) }
        }
        text = ""
    }

    func runSlash(_ line: String) async {
        guard let moss = model.moss else { return }
        var parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return }
        var name = parts.removeFirst()
        if moss.spec(name) == nil, let verb = parts.first, moss.spec("\(name).\(verb)") != nil { name = "\(name).\(verb)"; parts.removeFirst() }
        switch name {
        case "undo": await model.undoLastAI(); return
        case "new": await model.newNote(title: parts.isEmpty ? "Untitled" : parts.joined(separator: " ")); return
        case "import": NSApp.sendAction(#selector(AppDelegate.importScreenshot), to: nil, from: nil); return
        case "search", "find": model.showQuickOpen = true; return
        default: break
        }
        guard let spec = moss.spec(name) else { model.showToast("No command called \(name)"); return }
        var args: [String: JSON] = [:]
        let rest = parts.joined(separator: " ")
        if let first = spec.args.first, spec.args.filter(\.required).count <= 1, !rest.isEmpty {
            args[first.name] = .string(rest)
        } else {
            for (a, v) in zip(spec.args, parts) { args[a.name] = .string(v) }
        }
        if let o = await model.run(name, .object(args)) {
            model.showToast(String(o.result.message.prefix(200)), logID: o.entry?.id)
        }
    }
}

enum Fuzzy {
    /// Subsequence match with bonuses for word starts and contiguity. 0 means no match.
    static func score(_ query: String, _ target: String) -> Int {
        let q = Array(query.lowercased()), t = Array(target.lowercased())
        guard !q.isEmpty else { return 1 }
        var qi = 0, score = 0, last = -2
        for (i, c) in t.enumerated() where qi < q.count && c == q[qi] {
            score += 1
            if i == last + 1 { score += 3 }
            if i == 0 || [" ", ".", "-", "/", "_"].contains(t[i - 1]) { score += 4 }
            last = i; qi += 1
        }
        guard qi == q.count else { return 0 }
        if target.lowercased().hasPrefix(query.lowercased()) { score += 10 }
        return score
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
