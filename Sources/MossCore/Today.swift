import Foundation

/// Everything the Today page shows, computed from the index alone (so `moss today --json` and the app agree).
public struct Today: Codable, Sendable {
    public enum MeetingState: String, Codable, Sendable { case done, now, next, later }

    public struct Person: Codable, Sendable, Hashable { public var id: String?; public var name: String }

    public struct MeetingRow: Codable, Sendable, Identifiable {
        public var id: String { meeting.id }
        public var meeting: Meeting
        public var state: MeetingState
        public var status: String           // "done", "now", "in 12 min", ""
        public var memory: String?           // the one line under the title
        public var memoryIsAI: Bool
        public var people: [Person]
        public var lastNote: NoteRef?
        public var openPromises: [Promise]
        public var raise: [JotRef]           // things you jotted that you wanted to bring up
        public var jotsDuring: Int
    }

    public struct NoteRef: Codable, Sendable, Hashable { public var id: String; public var title: String; public var path: String; public var date: Date; public var excerpt: String }

    public struct Filed: Codable, Sendable, Hashable {
        public var entityID: String?
        public var label: String            // "@priya", "#ingestion-v2", "→ Promise · Sam"
        public var origin: LinkOrigin
        public var status: LinkStatus
        public var reason: String?
    }

    public struct JotRef: Codable, Sendable, Identifiable, Hashable {
        public var id: String
        public var time: Date
        public var text: String
        public var path: String
        public var author: Author
        public var filed: [Filed]
        public var isPromise: Bool
        public var important: Bool
    }

    public struct PromiseGroup: Codable, Sendable { public var name: String; public var items: [Promise] }

    public struct InProgress: Codable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var path: String
        public var detail: String
        public var summary: String?
    }

    public struct Resurfaced: Codable, Sendable {
        public var note: NoteRef
        public var quote: String
        public var reason: String
        public var label: String       // "from march"
        public var byAI: Bool
    }

    public var date: Date
    public var now: Date
    public var dayLabel: String
    public var nextMeetingLabel: String?
    public var meetings: [MeetingRow]
    public var jots: [JotRef]
    public var promises: [PromiseGroup]
    public var beforeYouGo: Bool
    public var inProgress: [InProgress]
    public var resurfaced: Resurfaced?
    public var tidyNote: String?
    public var fileCount: Int

    public var nextMeeting: MeetingRow? { meetings.first { $0.state == .next || $0.state == .now } }

    // MARK: building

    public static func bucket(for p: Promise, now: Date, calendar: Calendar = .current) -> DueBucket {
        let today = calendar.startOfDay(for: now)
        if let due = p.due {
            if due < calendar.date(byAdding: .day, value: 1, to: today)! { return .today }
            if due < calendar.date(byAdding: .day, value: 7, to: today)! { return .week }
            return .someday
        }
        if p.bucket == .today, p.created < today { return .week }   // "today" written on an earlier day without a date
        return p.bucket
    }

    public static func quote(from n: Note) -> String {
        let lines = n.body.split(separator: "\n").map { line -> String in
            var t = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- [ ] ", "- [x] ", "[] ", "[ ] ", "- ", "* ", "> "] where t.hasPrefix(marker) { t.removeFirst(marker.count) }
            return t
        }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("---") }
        let best = lines.max { $0.count < $1.count } ?? n.title
        return best.count > 220 ? String(best.prefix(217)) + "…" : best
    }

    static func clock12(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm"
        return f.string(from: d)
    }

    static func hourLabel(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.component(.minute, from: d) == 0 ? "h a" : "h:mm a"
        return f.string(from: d).lowercased()
    }

    public static func build(_ m: Moss, now: Date = Date(), calendar: Calendar = .current) -> Today {
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        let idx = m.index
        let entities = Dictionary(idx.entities().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Promises
        let allOpen = idx.promises(status: [.open, .suggested, .snoozed]).filter { p in
            if p.status == .snoozed { return (p.snoozedUntil ?? .distantFuture) <= now }
            return true
        }
        let doneToday = idx.promises(status: [.done]).filter { ($0.completed ?? .distantPast) >= dayStart }

        // Meetings
        let meetings = idx.meetings(from: dayStart, to: dayEnd)
        var rows: [MeetingRow] = []
        var nextAssigned = false
        for mt in meetings {
            var state: MeetingState
            var status = ""
            if mt.end <= now { state = .done; status = "done" }
            else if mt.start <= now { state = .now; status = "now"; nextAssigned = true }
            else if !nextAssigned { state = .next; nextAssigned = true
                let mins = Int(mt.start.timeIntervalSince(now) / 60)
                status = mins < 60 ? "in \(max(mins, 1)) min" : "at \(hourLabel(mt.start))"
            } else { state = .later }

            let people: [Person] = mt.attendees.map { name in
                let e = idx.entity(alias: name, kind: .person)
                return Person(id: e?.id, name: e?.name ?? name)
            }
            let personIDs = Set(people.compactMap(\.id))
            // last note with these people, before this meeting
            var lastNote: NoteRef?
            // Prefer what you wrote about the meeting's subject (a project named in its title), then the latest note with these people.
            var topicIDs = Set(idx.links(from: mt.id).filter { $0.kind == "topic" }.compactMap(\.to))
            for e in entities.values where e.kind == .topic && mt.title.lowercased().contains(e.name.lowercased()) { topicIDs.insert(e.id) }
            func usable(_ n: Note) -> Bool {
                n.id != mt.id && n.created < mt.start && !(n.kind == .meeting && n.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    && !idx.jots(forMeeting: mt.id).contains { $0.id == n.id }
            }
            var candidates: [Note] = []
            for tid in topicIDs { candidates += idx.notes(linkedTo: tid, limit: 10).filter { $0.kind != .jot } }
            if candidates.filter(usable).isEmpty { for pid in personIDs { candidates += idx.notes(linkedTo: pid, limit: 10) } }
            if let ln = candidates.filter(usable).max(by: { $0.created < $1.created }) {
                lastNote = NoteRef(id: ln.id, title: ln.title, path: ln.path, date: ln.created, excerpt: quote(from: ln))
            }
            let names = Set(people.map { $0.name.lowercased() } + people.compactMap { $0.id.flatMap { entities[$0] }.map { $0.slug } })
            let open = allOpen.filter { p in
                guard let c = p.counterpart?.lowercased() else { return false }
                if let e = idx.entity(alias: c, kind: .person) { return personIDs.contains(e.id) }
                return names.contains(c)
            }
            // things you wanted to raise: recent jots that mention these people and were not taken in a meeting
            let recent = idx.notes(kind: .jot, since: calendar.date(byAdding: .day, value: -7, to: dayStart)!, limit: 200)
            let raise = recent.filter { j in
                j.created < mt.start && idx.links(from: j.id).contains { l in l.to.map(personIDs.contains) ?? false } && !idx.links(from: j.id).contains { $0.kind == "meeting" }
            }.prefix(3).map { jotRef($0, idx: idx, entities: entities) }
            let during = idx.jots(forMeeting: mt.id)
            let side = m.vault.sidecar(mt.id)

            var memory: String?
            var memoryIsAI = false
            switch state {
            case .done:
                let lines = during.reduce(0) { $0 + $1.body.split(separator: "\n").count }
                    + (mt.hasNotes ? (idx.note(id: mt.id)?.body.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count ?? 0) : 0)
                let made = during.flatMap { idx.promises(noteID: $0.id) }.count + idx.promises(noteID: mt.id).count
                memory = lines == 0 ? "Done. No notes taken." : "Done. You took \(lines) line\(lines == 1 ? "" : "s")" + (made > 0 ? " and made \(made) new promise\(made == 1 ? "" : "s")." : ".")
            default:
                if let prep = side.prep?.text, !prep.isEmpty { memory = prep; memoryIsAI = true }
                else if let ln = lastNote {
                    let f = DateFormatter(); f.dateFormat = "MMM d"
                    memory = "Last noted \(f.string(from: ln.date)): \(ln.excerpt)"
                } else if !open.isEmpty {
                    memory = "\(open.count) open promise\(open.count == 1 ? "" : "s") between you."
                }
            }
            rows.append(MeetingRow(meeting: mt, state: state, status: status, memory: memory, memoryIsAI: memoryIsAI, people: people,
                                   lastNote: lastNote, openPromises: open, raise: Array(raise), jotsDuring: during.count))
        }

        // Jots today
        let jots = idx.notes(kind: .jot, since: dayStart, until: dayEnd, limit: 500).reversed().map { jotRef($0, idx: idx, entities: entities) }

        // Promise groups
        var groups: [String: [Promise]] = ["today": [], "this week": [], "someday": []]
        for p in allOpen {
            switch bucket(for: p, now: now) {
            case .today: groups["today"]!.append(p)
            case .week: groups["this week"]!.append(p)
            case .someday: groups["someday"]!.append(p)
            }
        }
        for p in doneToday { groups[bucket(for: p, now: p.completed ?? now) == .someday ? "someday" : (bucket(for: p, now: p.completed ?? now) == .week ? "this week" : "today")]!.append(p) }
        let beforeYouGo = calendar.component(.hour, from: now) >= 17
        let promiseGroups = ["today", "this week", "someday"].map { PromiseGroup(name: beforeYouGo && $0 == "today" ? "before you go" : $0, items: groups[$0]!) }

        // In progress: Write notes edited in the last 7 days
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: now)!
        let inProgress = idx.notes(kind: .note, since: weekAgo, sortBy: "modified", limit: 6).map { n -> InProgress in
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: n.modified), to: dayStart).day ?? 0
            let when: String
            if days == 0 { when = "edited today" } else if days == 1 { when = "edited yesterday" }
            else { let f = DateFormatter(); f.dateFormat = "EEEE"; when = "edited \(f.string(from: n.modified))" }
            var detail = "\(n.words.formatted()) words · \(when)"
            let topicIDs = Set(idx.links(from: n.id).compactMap(\.to))
            if let mt = meetings.first(where: { m2 in m2.end > now && (idx.links(from: m2.id).contains { $0.to.map(topicIDs.contains) ?? false } || m2.title.lowercased().contains(n.title.lowercased().prefix(12))) }) {
                detail += " · \(mt.title.lowercased().contains("review") ? "review" : "meeting") at \(clock12(mt.start))"
            }
            return InProgress(id: n.id, title: n.title, path: n.path, detail: detail, summary: m.vault.sidecar(n.id).summary?.text)
        }

        // Resurfaced
        var resurfaced: Resurfaced?
        let g = m.vault.garden()
        if let r = g.resurfaced, r.day == Dates.day(now), let n = idx.note(id: r.noteID) {
            resurfaced = Resurfaced(note: NoteRef(id: n.id, title: n.title, path: n.path, date: n.created, excerpt: quote(from: n)),
                                    quote: r.quote, reason: r.reason, label: monthLabel(n.created, now: now), byAI: r.by == "moss" || r.by == "agent")
        } else {
            resurfaced = heuristicResurface(m, now: now, meetings: rows)
        }

        let nextLabel = rows.first { $0.state == .next || $0.state == .now }.map { $0.state == .now ? "now: \($0.meeting.title)" : "next \($0.status)" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEEE, MMMM d"
        let tidy = (g.lastTidy.map { calendar.isDate($0, equalTo: now, toGranularity: .weekOfYear) } ?? false) ? g.tidyNote : nil
        return Today(date: dayStart, now: now, dayLabel: f.string(from: now), nextMeetingLabel: nextLabel, meetings: rows, jots: jots,
                     promises: promiseGroups, beforeYouGo: beforeYouGo, inProgress: inProgress, resurfaced: resurfaced, tidyNote: tidy,
                     fileCount: idx.count())
    }

    static func monthLabel(_ d: Date, now: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.component(.year, from: d) == Calendar.current.component(.year, from: now) ? "MMMM" : "MMMM yyyy"
        return "from " + f.string(from: d).lowercased()
    }

    static func jotRef(_ n: Note, idx: Index, entities: [String: Entity]) -> JotRef {
        var filed: [Filed] = []
        for l in idx.links(from: n.id) where l.status != .dismissed && l.kind != "meeting" {
            if let to = l.to, let e = entities[to] {
                filed.append(Filed(entityID: e.id, label: "\(e.kind == .person ? "@" : "#")\(e.slug)", origin: l.origin, status: l.status, reason: l.reason))
            }
        }
        let ps = idx.promises(noteID: n.id)
        return JotRef(id: n.id, time: n.created, text: n.body.trimmingCharacters(in: .whitespacesAndNewlines), path: n.path, author: n.author,
                      filed: filed, isPromise: !ps.isEmpty, important: Syntax.isImportant(n.body))
    }

    /// Without AI: an old note that shares a person or topic with today's meetings.
    static func heuristicResurface(_ m: Moss, now: Date, meetings: [MeetingRow]) -> Resurfaced? {
        let idx = m.index
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: now)!
        for row in meetings where row.state != .done {
            var ids = Set(row.people.compactMap(\.id))
            for l in idx.links(from: row.meeting.id) { if let t = l.to { ids.insert(t) } }
            for word in row.meeting.title.split(separator: " ") where word.count > 3 {
                if let e = idx.entity(alias: String(word), kind: .topic) { ids.insert(e.id) }
            }
            for id in ids {
                if let n = idx.notes(linkedTo: id, limit: 100).filter({ $0.created < cutoff && $0.author == .you }).last {
                    let e = idx.entity(id: id)
                    let f = DateFormatter(); f.dateFormat = "MMMM"
                    return Resurfaced(note: NoteRef(id: n.id, title: n.title, path: n.path, date: n.created, excerpt: quote(from: n)),
                                      quote: quote(from: n),
                                      reason: "You noted this about \(e?.name ?? "this") in \(f.string(from: n.created)); it's on your \(hourLabel(row.meeting.start)) agenda.",
                                      label: monthLabel(n.created, now: now), byAI: false)
                }
            }
        }
        return nil
    }

    public var plainText: String {
        var out = ["\(dayLabel)" + (nextMeetingLabel.map { "  ·  \($0)" } ?? ""), ""]
        out.append("MEETINGS")
        if meetings.isEmpty { out.append("  none") }
        for r in meetings {
            out.append("  \(Today.clock12(r.meeting.start).padding(toLength: 6, withPad: " ", startingAt: 0)) \(r.meeting.title)\(r.status.isEmpty ? "" : "  · \(r.status)")")
            if let mem = r.memory { out.append("         \(r.memoryIsAI ? "[moss] " : "")\(mem)") }
        }
        out.append(""); out.append("JOTS TODAY")
        if jots.isEmpty { out.append("  none") }
        for j in jots { out.append("  \(Today.clock12(j.time).padding(toLength: 6, withPad: " ", startingAt: 0)) \(j.text.replacingOccurrences(of: "\n", with: " "))") }
        out.append(""); out.append("PROMISES")
        for g in promises {
            out.append("  \(g.name)")
            if g.items.isEmpty { out.append("    –") }
            for p in g.items { out.append("    \(p.status == .done ? "✓" : "○") \(p.text)\(p.status == .suggested ? "  · new" : "")  [\(p.id)]") }
        }
        if !inProgress.isEmpty {
            out.append(""); out.append("IN PROGRESS")
            for i in inProgress { out.append("  \(i.title)  · \(i.detail)") }
        }
        if let r = resurfaced {
            out.append(""); out.append(r.label.uppercased())
            out.append("  “\(r.quote)”"); out.append("  \(r.reason)")
        }
        return out.joined(separator: "\n")
    }
}
