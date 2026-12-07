import Foundation

/// The gardener: small background jobs that work only through commands, each with a narrow allowlist.
/// It can file, link, suggest and summarize. It can never change a word you wrote: `note.edit_body` refuses the `moss` actor.
public final class Gardener: @unchecked Sendable {
    public let moss: Moss
    public var provider: (any AIProvider)?

    /// Uses the provider the current profile allows (Copilot at work), or none when AI is off.
    public init(moss: Moss) {
        self.moss = moss
        self.provider = AI.provider(for: moss.config)
    }

    /// Uses exactly this provider; nil means on-device heuristics only.
    public init(moss: Moss, provider: (any AIProvider)?) {
        self.moss = moss
        self.provider = provider
    }

    public enum Job: String, CaseIterable, Sendable { case links, promises, prep, summary, resurface, tidy }

    static let allowlist: [Job: Set<String>] = [
        .links: ["link.suggest"],
        .promises: ["promise.suggest"],
        .prep: ["sidecar.write"],
        .summary: ["sidecar.write"],
        .resurface: ["today.resurface"],
        .tidy: ["note.move", "topic.merge"],
    ]

    @discardableResult
    func call(_ job: Job, _ command: String, _ args: JSON, reason: String) async throws -> RunOutcome {
        guard Self.allowlist[job]?.contains(command) == true else { throw MossError("The \(job.rawValue) job may not call \(command).") }
        return try await moss.run(command, args, CommandContext(actor: .moss, reason: reason, process: "gardener"))
    }

    // MARK: on save: links and promises

    /// Runs after a jot or note is saved. Returns the log entries it created.
    @discardableResult
    public func tend(noteID: String) async -> [ActionEntry] {
        guard let note = moss.index.note(id: noteID), note.author == .you || note.kind == .jot else { return [] }
        var entries: [ActionEntry] = []
        let entities = moss.index.entities()
        let existing = Set(moss.index.links(from: note.id).filter { $0.status != .dismissed || true }.compactMap(\.to))
        let known = Set(moss.index.promises(noteID: note.id).map { $0.text.lowercased() })

        var suggestions: [(Entity, String, Double)] = []
        var promiseDrafts: [(text: String, owner: String, counterpart: String?, due: String?)] = []

        if let provider {
            let list = entities.map { "\($0.id)\t\($0.kind.rawValue)\t\($0.name)\t\($0.aliases.joined(separator: ", "))" }.joined(separator: "\n")
            let system = """
            You file notes for a notes app. Never rewrite the note. Reply with JSON only:
            {"links":[{"id":"<entity id from the list>","reason":"<one short line>","confidence":0.0-1.0}],
             "promises":[{"text":"<the commitment, short, in the note's words>","owner":"me|them","counterpart":"<name or null>","due":"today|week|someday|<weekday>"}]}
            Link only to entities in the list that the note is clearly about. A promise is something the writer or someone else committed to do.
            Skip anything already marked with [] or a task box. Return empty arrays when unsure.
            """
            let prefs = moss.vault.garden().preferences.suffix(30).joined(separator: "\n")
            let prompt = "Entities (id, kind, name, aliases):\n\(list)\n\nThings the person asked you not to do:\n\(prefs)\n\nNote (\(note.kind.rawValue), \(Dates.format(note.created))):\n\(note.body)"
            if let reply = try? await provider.complete(system: system, prompt: prompt), let json = AI.extractJSON(reply) {
                for l in json["links"]?.array ?? [] {
                    if let id = l["id"]?.string, let e = entities.first(where: { $0.id == id }) {
                        suggestions.append((e, l["reason"]?.string ?? "mentioned in this note", l["confidence"]?.double ?? 0.7))
                    }
                }
                for p in json["promises"]?.array ?? [] {
                    if let t = p["text"]?.string { promiseDrafts.append((t, p["owner"]?.string ?? "me", p["counterpart"]?.string, p["due"]?.string)) }
                }
            }
        }
        if provider == nil || (suggestions.isEmpty && promiseDrafts.isEmpty) {
            // On-device fallback: names and aliases you wrote without an @ or #.
            let lower = " " + note.body.lowercased().replacingOccurrences(of: "\n", with: " ") + " "
            for e in entities {
                let keys = Set([e.name.lowercased()] + e.aliases.filter { $0.count >= 3 })
                if let k = keys.first(where: { key in
                    let pattern = "\\b" + NSRegularExpression.escapedPattern(for: key) + "\\b"
                    return lower.range(of: pattern, options: .regularExpression) != nil && !lower.contains("@" + key) && !lower.contains("#" + key)
                }) {
                    suggestions.append((e, "mentions \(k == e.name.lowercased() ? e.name : "“\(k)”")", 0.6))
                }
            }
            for sentence in note.body.components(separatedBy: CharacterSet(charactersIn: ".\n;")) {
                let s = sentence.trimmingCharacters(in: .whitespaces)
                guard s.count > 8, !s.hasPrefix("[]"), !s.hasPrefix("[ ]"), !s.hasPrefix("- ["), Syntax.looksLikePromise(s) else { continue }
                let (owner, counterpart) = Syntax.owner(of: s)
                promiseDrafts.append((s, owner.rawValue, counterpart, nil))
            }
        }

        for (e, reason, confidence) in suggestions where !existing.contains(e.id) {
            if let o = try? await call(.links, "link.suggest", ["note": .string(note.id), "to": .string(e.id), "confidence": .number(confidence), "reason": .string(reason)],
                                       reason: reason), let entry = o.entry, o.result.output["existing"] == nil { entries.append(entry) }
        }
        for p in promiseDrafts where !known.contains(p.text.lowercased()) {
            var args: JSON = ["note": .string(note.id), "text": .string(p.text), "owner": .string(p.owner == "them" ? "them" : "me")]
            if case .object(var o) = args {
                if let c = p.counterpart, c != "null" { o["counterpart"] = .string(c.lowercased().replacingOccurrences(of: "@", with: "")) }
                if let d = p.due { o["due"] = .string(d) }
                args = .object(o)
            }
            if let o = try? await call(.promises, "promise.suggest", args, reason: "sounds like a commitment"), let entry = o.entry, o.result.output["existing"] == nil {
                entries.append(entry)
            }
        }
        return entries
    }

    // MARK: meeting prep, ten minutes before

    @discardableResult
    public func prep(meetingID: String, now: Date = Date()) async -> ActionEntry? {
        guard let provider else { return nil }
        let today = Today.build(moss, now: now)
        guard let row = today.meetings.first(where: { $0.meeting.id == meetingID }) else { return nil }
        var context = "Meeting: \(row.meeting.title) at \(Dates.clock(row.meeting.start)). Attendees: \(row.people.map(\.name).joined(separator: ", "))\n"
        if let ln = row.lastNote { context += "Last note with them (\(Dates.day(ln.date))): \(moss.index.note(id: ln.id)?.body.prefix(1500) ?? "")\n" }
        if !row.openPromises.isEmpty { context += "Open promises: " + row.openPromises.map(\.text).joined(separator: "; ") + "\n" }
        if !row.raise.isEmpty { context += "Recent jots: " + row.raise.map(\.text).joined(separator: "; ") + "\n" }
        let system = "Write one or two short sentences of meeting prep for the notes app's Today page. Plain, specific, no greeting, no bullet points. Only use facts given."
        guard let text = try? await provider.complete(system: system, prompt: context), !text.isEmpty else { return nil }
        return try? await call(.prep, "sidecar.write", ["id": .string(meetingID), "field": "prep", "text": .string(text)], reason: "meeting prep").entry
    }

    // MARK: summary of a Write note

    @discardableResult
    public func summarize(noteID: String) async -> ActionEntry? {
        guard let provider, let n = moss.index.note(id: noteID), n.words > 60 else { return nil }
        let system = "Summarize this document in one sentence of at most 25 words, for the margin of a writing app. No preamble."
        guard let text = try? await provider.complete(system: system, prompt: String(n.body.prefix(12000))), !text.isEmpty else { return nil }
        return try? await call(.summary, "sidecar.write", ["id": .string(noteID), "field": "summary", "text": .string(text)], reason: "idle summary").entry
    }

    // MARK: resurfacing, each morning

    @discardableResult
    public func resurface(now: Date = Date()) async -> ActionEntry? {
        guard let provider else { return nil }
        let today = Today.build(moss, now: now)
        let cutoff = Calendar.current.date(byAdding: .day, value: -21, to: now)!
        let old = moss.index.notes(until: cutoff, limit: 400).filter { $0.author == .you && $0.words > 8 }
        guard !old.isEmpty else { return nil }
        let candidates = old.prefix(120).map { "\($0.id)\t\(Dates.day($0.created))\t\($0.title)\t\(Today.quote(from: $0).prefix(160))" }.joined(separator: "\n")
        let agenda = today.meetings.map { "\(Dates.clock($0.meeting.start)) \($0.meeting.title) with \($0.people.map(\.name).joined(separator: ", "))" }.joined(separator: "\n")
        let system = """
        Pick the one old note most worth rereading today, given today's agenda. Reply with JSON only:
        {"id":"<note id>","quote":"<a sentence copied exactly from it>","reason":"<one line, e.g. You noted this about X in March; it's on your 2 pm agenda>"}
        """
        guard let reply = try? await provider.complete(system: system, prompt: "Agenda:\n\(agenda)\n\nOld notes (id, date, title, excerpt):\n\(candidates)"),
              let json = AI.extractJSON(reply), let id = json["id"]?.string, let n = moss.index.note(id: id) else { return nil }
        var quote = json["quote"]?.string ?? Today.quote(from: n)
        if !n.body.contains(quote) { quote = Today.quote(from: n) } // only ever show your exact words
        return try? await call(.resurface, "today.resurface", ["note": .string(id), "quote": .string(quote), "reason": .string(json["reason"]?.string ?? "")], reason: "morning resurfacing").entry
    }

    // MARK: weekly tidy

    /// Folds duplicate topics Moss created (e.g. #ingestion and #ingestion-v2 stay; #api and #apis merge).
    @discardableResult
    public func tidy(now: Date = Date()) async -> [ActionEntry] {
        var entries: [ActionEntry] = []
        let topics = moss.index.entities(kind: .topic)
        var seen: [String: Entity] = [:]
        for t in topics.sorted(by: { $0.author == .you && $1.author != .you }) {
            var key = t.slug
            if key.hasSuffix("s"), key.count > 3 { key.removeLast() }
            if let keep = seen[key], t.author != .you {
                if let e = try? await call(.tidy, "topic.merge", ["from": .string(t.id), "into": .string(keep.id)], reason: "same topic as \(keep.name)").entry { entries.append(e) }
            } else { seen[key] = t }
        }
        var g = moss.vault.garden()
        g.lastTidy = now
        g.tidyNote = entries.isEmpty ? nil : "I tidied \(entries.count) thing\(entries.count == 1 ? "" : "s") over the weekend."
        try? moss.vault.saveGarden(g)
        return entries
    }
}

extension Moss {
    func registerAI() {
        register("meeting.import", "Import meetings from a screenshot of your calendar (or from drafts an agent already read).",
                 args: [("image", "string", false, "path to a PNG/JPEG screenshot"), ("drafts", "array", false, "[{title,start,end,attendees}]"),
                        ("date", "date", false, "the day shown (default today)")]) { m, a, ctx in
            let day = Dates.parse(a["date"]?.string) ?? ctx.now
            var drafts: [MeetingImport.Draft] = []
            var via = "drafts"
            if let path = a["image"]?.string {
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                guard let data = try? Data(contentsOf: url) else { throw MossError.notFound(path) }
                (drafts, via) = try await MeetingImport.drafts(fromImage: data, day: day, provider: AI.provider(for: m.config))
            } else if let list = a["drafts"]?.array {
                drafts = list.compactMap { j in
                    guard let t = j["title"]?.string, let s = Dates.parse(j["start"]?.string) else { return nil }
                    return MeetingImport.Draft(title: t, start: s, end: Dates.parse(j["end"]?.string) ?? s.addingTimeInterval(1800), attendees: j["attendees"]?.stringArray ?? [])
                }
            }
            guard !drafts.isEmpty else { throw MossError("No meetings found in that image.") }
            var inverses: [JSON] = []
            var ids: [JSON] = []
            for d in drafts {
                let ext = Text.hash("\(d.title.lowercased())|\(Dates.format(d.start))", length: 10)
                let r = try await m.handlers["meeting.upsert"]!.1(m, ["title": .string(d.title), "start": .string(Dates.format(d.start)), "end": .string(Dates.format(d.end)),
                                                                      "attendees": .array(d.attendees.map(JSON.string)), "source": "screenshot", "external_id": .string(ext)], ctx)
                if let inv = r.inverse { inverses.append(try JSON.from(inv)) }
                ids.append(r.output["id"] ?? .null)
            }
            let span = "\(Today.clock12(drafts.first!.start)) to \(Today.clock12(drafts.map(\.end).max()!))"
            return CommandResult(output: ["meetings": try JSON.from(drafts), "ids": .array(ids), "via": .string(via)],
                                 message: "\(drafts.count) meetings added, \(span) (read \(via))",
                                 inverse: Invocation("batch", ["steps": .array(inverses.reversed())]))
        }

        register("meeting.preview", "Read a calendar screenshot and show the meetings it would add, without adding them.",
                 args: [("image", "string", true, "path to the screenshot"), ("date", "date", false, "the day shown")], mutates: false) { m, a, ctx in
            let day = Dates.parse(a["date"]?.string) ?? ctx.now
            let url = URL(fileURLWithPath: ((a["image"]?.string ?? "") as NSString).expandingTildeInPath)
            guard let data = try? Data(contentsOf: url) else { throw MossError.notFound(url.path) }
            let (drafts, via) = try await MeetingImport.drafts(fromImage: data, day: day, provider: AI.provider(for: m.config))
            return CommandResult(output: ["meetings": try JSON.from(drafts), "via": .string(via)],
                                 message: drafts.isEmpty ? "No meetings found." : "Found \(drafts.count) meetings, \(Today.clock12(drafts.first!.start)) to \(Today.clock12(drafts.map(\.end).max()!)) (read \(via)):\n" +
                                    drafts.map { "  \(Today.clock12($0.start))–\(Today.clock12($0.end))  \($0.title)\($0.attendees.isEmpty ? "" : "  · " + $0.attendees.joined(separator: ", "))" }.joined(separator: "\n"))
        }

        register("batch", "Run several inverse steps (used by undo).", args: [("steps", "array", true, "invocations")], hidden: true) { m, a, ctx in
            var changed: [String] = []
            for step in a["steps"]?.array ?? [] {
                let inv = try step.decode(Invocation.self)
                guard let (_, h) = m.handlers[inv.command] else { continue }
                changed += try await h(m, inv.args, ctx).changed
            }
            return CommandResult(output: .null, message: "ran \(a["steps"]?.array?.count ?? 0) steps", changed: changed)
        }

        register("garden.run", "Run a gardener job now: links, promises, prep, summary, resurface or tidy.",
                 args: [("job", "string", true, "job name"), ("id", "string", false, "note or meeting id")], actors: [.you, .cli, .system], mutates: false) { m, a, ctx in
            let g = Gardener(moss: m)
            let job = a["job"]?.string ?? ""
            var entries: [ActionEntry] = []
            switch job {
            case "links", "promises": entries = await g.tend(noteID: try m.resolveNote(a["id"]).id)
            case "prep": if let e = await g.prep(meetingID: a["id"]?.string ?? "", now: ctx.now) { entries = [e] }
            case "summary": if let e = await g.summarize(noteID: try m.resolveNote(a["id"]).id) { entries = [e] }
            case "resurface": if let e = await g.resurface(now: ctx.now) { entries = [e] }
            case "tidy": entries = await g.tidy(now: ctx.now)
            default: throw MossError("Unknown job \(job)")
            }
            return CommandResult(output: try JSON.from(entries), message: entries.isEmpty ? "nothing to do (AI: \(g.provider?.label ?? "off"))" :
                                    entries.map { "\($0.summary)   (moss, undo: \($0.id))" }.joined(separator: "\n"))
        }

        register("ai.status", "Which AI provider the current profile uses.", mutates: false) { m, _, _ in
            let c = m.config
            let p = AI.provider(for: c)
            return CommandResult(output: ["profile": .string(c.profile.rawValue), "configured": .string(c.active.provider.rawValue),
                                          "effective": .string(c.effectiveProvider.rawValue), "ready": .bool(p != nil), "label": .string(p?.label ?? "off")],
                                 message: "profile \(c.profile.rawValue) · \(p?.label ?? "AI off (on-device heuristics only)")")
        }
    }
}
