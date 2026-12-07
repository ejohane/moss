import SwiftUI
import MossCore

/// One page that answers "what matters right now?" Flat, no cards, sans type. Re-renders every minute.
struct TodayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let t = model.today {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        header(t).padding(.bottom, 26)
                        HStack(alignment: .top, spacing: 72) {
                            VStack(alignment: .leading, spacing: 26) {
                                MeetingsSection(today: t)
                                JotsTodaySection(jots: t.jots)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1.65)
                            VStack(alignment: .leading, spacing: 34) {
                                if let tidy = t.tidyNote { MossText(text: tidy, size: 13, reason: "Weekly tidy, Sunday night") }
                                PromisesSection(groups: t.promises)
                                if !t.inProgress.isEmpty { InProgressSection(items: t.inProgress, meetings: t.meetings) }
                                if let r = t.resurfaced { ResurfacedSection(r: r) }
                            }
                            .frame(maxWidth: 380, alignment: .leading)
                            .frame(minWidth: 240)
                        }
                    }
                    .padding(EdgeInsets(top: 28, leading: 40, bottom: 28, trailing: 72))
                }
                CommandBar().padding(EdgeInsets(top: 0, leading: 40, bottom: 22, trailing: 72))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(Theme.sans(14))
        .monospacedDigit()
    }

    func header(_ t: Today) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(t.dayLabel).font(Theme.sans(13)).foregroundStyle(Theme.bark)
                Text(t.beforeYouGo ? "Before you go" : "Today").font(Theme.sans(30, .bold)).tracking(-0.6)
            }
            Spacer()
            Text([Today.clock(t.now), t.nextMeetingLabel].compactMap { $0 }.joined(separator: " · "))
                .font(Theme.sans(13)).foregroundStyle(Theme.bark)
                .accessibilityIdentifier("today-clock")
        }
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
                Button("all jots") { model.mode = .jot; model.route = nil }.buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.bark)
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
