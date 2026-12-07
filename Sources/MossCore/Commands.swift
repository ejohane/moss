import Foundation

private let humans: [Actor] = [.you, .cli]
private let everyone: [Actor] = Actor.allCases

extension Moss {
    func registerAll() {
        registerNotes()
        registerJots()
        registerMeetings()
        registerEntities()
        registerPromises()
        registerSystem()
        registerAI()
    }

    // MARK: - Notes

    private func registerNotes() {
        register("note.create", "Create a note in notes/ (or another folder). AI-written notes are marked author: moss and shown in green.",
                 args: [("title", "string", true, "title"), ("body", "string", false, "Markdown body"), ("folder", "string", false, "folder, default notes")]) { m, a, ctx in
            let title = a["title"]?.string ?? "Untitled"
            let folder = a["folder"]?.string ?? "notes"
            let path = m.vault.uniquePath(folder: folder, base: Text.slug(title))
            var fm = FrontMatter()
            let id = Text.newID()
            fm["id"] = id
            fm["kind"] = "note"
            fm.setString("title", title)
            fm["created"] = Dates.format(ctx.now)
            let author = m.author(for: ctx.actor)
            if author != .you { fm["author"] = author.rawValue }
            let body = a["body"]?.string ?? "# \(title)\n\n"
            try m.write(path, fm.rendered + body)
            return CommandResult(output: ["id": .string(id), "path": .string(path)], message: "note created \(path)",
                                 inverse: Invocation("note.trash", ["id": .string(id), "created_by_command": true]), changed: [path])
        }

        register("note.open", "Return one note with its body, links, promises and AI notes.", args: [("id", "string", true, "id or path")], mutates: false) { m, a, _ in
            let n = try m.resolveNote(a["id"])
            let side = m.vault.sidecar(n.id)
            return CommandResult(output: [
                "note": try JSON.from(n),
                "links": try JSON.from(m.index.links(from: n.id)),
                "promises": try JSON.from(m.index.promises(noteID: n.id)),
                "summary": side.summary.map { .string($0.text) } ?? .null,
            ], message: n.path)
        }

        register("note.list", "List notes, newest first.", args: [("kind", "string", false, "jot, note, meeting, person, topic"), ("limit", "int", false, "default 50")], mutates: false) { m, a, _ in
            let kind = a["kind"]?.string.flatMap(NoteKind.init(rawValue:))
            let notes = m.index.notes(kind: kind, limit: a["limit"]?.int ?? 50)
            return CommandResult(output: try JSON.from(notes.map { ["id": $0.id, "path": $0.path, "title": $0.title, "kind": $0.kind.rawValue, "created": Dates.format($0.created)] }),
                                 message: notes.map { "\($0.id)  \($0.path)  \($0.title)" }.joined(separator: "\n"))
        }

        register("note.search", "Full-text search across every note.", args: [("query", "string", true, "words to find")], mutates: false) { m, a, _ in
            let hits = m.index.search(a["query"]?.string ?? "")
            return CommandResult(output: try JSON.from(hits.map { ["id": $0.note.id, "path": $0.note.path, "title": $0.note.title, "snippet": $0.snippet] }),
                                 message: hits.isEmpty ? "no matches" : hits.map { "\($0.note.path)  \($0.snippet)" }.joined(separator: "\n"))
        }

        register("note.move", "Move a note to another folder. Changes its path, never its content.",
                 args: [("id", "string", true, "note"), ("to", "string", true, "folder or full path")]) { m, a, _ in
            let n = try m.resolveNote(a["id"])
            var to = a["to"]?.string ?? ""
            if !to.hasSuffix(".md") { to = m.vault.uniquePath(folder: to.trimmingCharacters(in: CharacterSet(charactersIn: "/")), base: (n.path as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")) }
            guard !m.vault.exists(to) else { throw MossError("\(to) already exists") }
            let before = m.vault.read(n.path)
            try m.vault.move(n.path, to: to)
            try m.index.remove(path: n.path)
            try m.index.update(path: to)
            assert(before == m.vault.read(to))
            return CommandResult(output: ["id": .string(n.id), "from": .string(n.path), "path": .string(to)], message: "moved \(n.path) → \(to)",
                                 inverse: Invocation("note.move", ["id": .string(n.id), "to": .string(n.path)]), changed: [n.path, to])
        }

        register("note.rename", "Rename a note's file. Only the path changes.", args: [("id", "string", true, "note"), ("name", "string", true, "new file name")]) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            let folder = (n.path as NSString).deletingLastPathComponent
            let to = m.vault.uniquePath(folder: folder.isEmpty ? "." : folder, base: Text.slug(a["name"]?.string ?? n.title)).replacingOccurrences(of: "./", with: "")
            return try await m.handlers["note.move"]!.1(m, ["id": .string(n.id), "to": .string(to)], ctx)
        }

        register("note.edit_body", "Replace a note's text. Only you can do this; AI proposes edits with note.propose_edit.",
                 args: [("id", "string", true, "note"), ("body", "string", true, "the full new body")], actors: humans) { m, a, _ in
            let n = try m.resolveNote(a["id"])
            guard let text = m.vault.read(n.path) else { throw MossError.notFound(n.path) }
            let (fm, oldBody) = FrontMatter.split(text)
            let newBody = a["body"]?.string ?? ""
            if newBody == oldBody { return CommandResult(output: ["id": .string(n.id), "changed": false], message: "no change") }
            try m.write(n.path, (fm?.rendered ?? "") + newBody)
            return CommandResult(output: ["id": .string(n.id), "path": .string(n.path), "changed": true], message: "edited \(n.path)",
                                 inverse: Invocation("note.edit_body", ["id": .string(n.id), "body": .string(oldBody)]), changed: [n.path])
        }

        register("note.propose_edit", "Propose a new body for a note. It is applied only when you accept it in Moss.",
                 args: [("id", "string", true, "note"), ("body", "string", true, "proposed body"), ("reason", "string", false, "one line why")]) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            var side = m.vault.sidecar(n.id)
            let p = Sidecar.Proposal(id: Text.newID(), body: a["body"]?.string ?? "", reason: a["reason"]?.string ?? ctx.reason ?? "", by: ctx.actor.rawValue, at: ctx.now)
            let before = side
            side.proposals.append(p)
            try m.vault.saveSidecar(n.id, side)
            try m.index.update(path: n.path)
            return CommandResult(output: ["proposal": .string(p.id)], message: "proposed an edit to \(n.title); waiting for you",
                                 inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
        }

        register("note.accept_proposal", "Accept a proposed edit. Recorded as your edit.", args: [("id", "string", true, "note"), ("proposal", "string", true, "proposal id")], actors: humans) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            var side = m.vault.sidecar(n.id)
            guard let p = side.proposals.first(where: { $0.id == a["proposal"]?.string }) else { throw MossError.notFound("proposal") }
            let r = try await m.handlers["note.edit_body"]!.1(m, ["id": .string(n.id), "body": .string(p.body)], ctx)
            side.proposals.removeAll { $0.id == p.id }
            try m.vault.saveSidecar(n.id, side)
            return CommandResult(output: r.output, message: "accepted proposal on \(n.title)", inverse: r.inverse, changed: r.changed)
        }

        register("note.trash", "Move a note to Moss's trash (.moss/trash). AI may only trash notes it wrote.", args: [("id", "string", true, "note")]) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            if ctx.actor.isAI, n.author == .you { throw MossError.forbidden("note.trash on a note you wrote", ctx.actor) }
            let trashed = try m.vault.trash(n.path)
            try m.index.remove(path: n.path)
            return CommandResult(output: ["id": .string(n.id), "trashed": .string(trashed)], message: "trashed \(n.path)",
                                 inverse: Invocation("note.restore", ["from": .string(trashed), "to": .string(n.path)]), changed: [n.path])
        }

        register("note.restore", "Restore a trashed note.", args: [("from", "string", true, "trash path"), ("to", "string", true, "original path")], hidden: true) { m, a, _ in
            let from = a["from"]?.string ?? "", to = a["to"]?.string ?? ""
            guard !m.vault.exists(to) else { throw MossError("\(to) already exists") }
            try m.vault.move(from, to: to)
            try m.index.update(path: to)
            return CommandResult(output: ["path": .string(to)], message: "restored \(to)", inverse: Invocation("note.trash", ["id": .string(to)]), changed: [to])
        }

        register("sidecar.write", "Write AI output (summary or meeting prep) beside a note. Never inside it.",
                 args: [("id", "string", true, "note"), ("field", "string", true, "summary or prep"), ("text", "string", true, "the text")]) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            var side = m.vault.sidecar(n.id)
            let before = side
            let note = Sidecar.AINote(text: a["text"]?.string ?? "", by: ctx.actor.rawValue, at: ctx.now)
            switch a["field"]?.string {
            case "prep": side.prep = note
            default: side.summary = note
            }
            try m.vault.saveSidecar(n.id, side)
            return CommandResult(output: ["id": .string(n.id)], message: "\(a["field"]?.string ?? "summary") for \(n.title)",
                                 inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
        }

        register("sidecar.restore", "Put a note's sidecar back to an earlier state.", args: [("id", "string", true, "note"), ("sidecar", "object", true, "state")], hidden: true) { m, a, _ in
            let n = try m.resolveNote(a["id"])
            let before = m.vault.sidecar(n.id)
            let s = try (a["sidecar"] ?? [:]).decode(Sidecar.self)
            try m.vault.saveSidecar(n.id, s)
            try m.index.update(path: n.path)
            return CommandResult(output: .null, message: "restored AI notes for \(n.title)",
                                 inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
        }
    }

    // MARK: - Jots

    private func registerJots() {
        register("jot.create", "Save a jot exactly as typed, in jots/. Links @people and #topics, and [] makes it a promise.",
                 args: [("text", "string", true, "the jot"), ("meeting", "string", false, "meeting id; defaults to the one running now")]) { m, a, ctx in
            let text = a["text"]?.string ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MossError("A jot needs some words.") }
            let path = m.vault.uniquePath(folder: "jots", base: Dates.stamp(ctx.now))
            var fm = FrontMatter()
            let id = Text.newID()
            fm["id"] = id
            fm["kind"] = "jot"
            fm["created"] = Dates.format(ctx.now)
            let running = a["meeting"]?.string ?? m.index.meetings(from: ctx.now.addingTimeInterval(-6 * 3600), to: ctx.now.addingTimeInterval(60))
                .last { $0.start <= ctx.now && $0.end > ctx.now }?.id
            if let running { fm["meeting"] = running }
            let author = m.author(for: ctx.actor)
            if author != .you { fm["author"] = author.rawValue }
            let body = text.hasSuffix("\n") ? text : text + "\n"
            try m.write(path, fm.rendered + body)
            // People and topics you named that Moss does not know yet get a small file of their own (undoable).
            var created: [String] = []
            for name in Syntax.mentions(text) where m.index.entity(alias: name, kind: .person) == nil {
                created.append(try m.createEntity(kind: .person, name: name.capitalized, aliases: [name], author: .moss, now: ctx.now).path)
            }
            for name in Syntax.topics(text) where m.index.entity(alias: name, kind: .topic) == nil {
                created.append(try m.createEntity(kind: .topic, name: name.replacingOccurrences(of: "-", with: " ").capitalized, aliases: [name], author: .moss, now: ctx.now).path)
            }
            if !created.isEmpty { try m.index.update(path: path) }
            let note = m.index.note(path: path)
            return CommandResult(output: ["id": .string(id), "path": .string(path), "meeting": running.json,
                                          "links": try JSON.from(m.index.links(from: id)), "created": try JSON.from(created),
                                          "promises": try JSON.from(m.index.promises(noteID: id))],
                                 message: "jot saved  \(path)" + (note.map { m.index.promises(noteID: $0.id).isEmpty ? "" : "  (promise)" } ?? ""),
                                 inverse: Invocation("jot.discard", ["id": .string(id), "created": try JSON.from(created)]), changed: [path] + created)
        }

        register("jot.discard", "Remove a jot that was just created (the undo of jot.create).", args: [("id", "string", true, "jot")], hidden: true) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            let trashed = try m.vault.trash(n.path)
            try m.index.remove(path: n.path)
            for p in a["created"]?.stringArray ?? [] where m.vault.exists(p) {
                // Only remove entity files Moss made for this jot if nothing else uses them.
                if let e = m.index.note(path: p), m.index.links(to: e.id).filter({ $0.from != n.id }).isEmpty {
                    _ = try m.vault.trash(p); try m.index.remove(path: p)
                }
            }
            try m.index.reindexLinksAfterEntityChange()
            return CommandResult(output: ["trashed": .string(trashed)], message: "removed jot \(n.path)",
                                 inverse: Invocation("note.restore", ["from": .string(trashed), "to": .string(n.path)]), changed: [n.path])
        }

        register("jot.promote", "Turn a jot into a Write note (moves it to notes/; the text is not changed).", args: [("id", "string", true, "jot")]) { m, a, ctx in
            let n = try m.resolveNote(a["id"])
            let to = m.vault.uniquePath(folder: "notes", base: Text.slug(n.title))
            try m.vault.move(n.path, to: to)
            try m.index.remove(path: n.path)
            if let text = m.vault.read(to), FrontMatter.split(text).0 != nil {
                try m.rewriteFrontMatter(to) { $0["kind"] = "note" }
            } else { try m.index.update(path: to) }
            return CommandResult(output: ["id": .string(n.id), "path": .string(to)], message: "promoted to \(to)",
                                 inverse: Invocation("jot.demote", ["id": .string(n.id), "to": .string(n.path)]), changed: [n.path, to])
        }

        register("jot.demote", "Undo a promotion.", args: [("id", "string", true, "note"), ("to", "string", true, "original jot path")], hidden: true) { m, a, _ in
            let n = try m.resolveNote(a["id"])
            let to = a["to"]?.string ?? ""
            try m.vault.move(n.path, to: to)
            try m.index.remove(path: n.path)
            try m.rewriteFrontMatter(to) { $0["kind"] = "jot" }
            return CommandResult(output: ["path": .string(to)], message: "back to \(to)", inverse: Invocation("jot.promote", ["id": .string(n.id)]), changed: [to])
        }
    }

    // MARK: - Meetings

    private func registerMeetings() {
        register("meeting.upsert", "Add or update a meeting. Idempotent on source plus external id.",
                 args: [("title", "string", true, "title"), ("start", "date", true, "ISO 8601 or yyyy-MM-dd HH:mm"), ("end", "date", false, "end time"),
                        ("attendees", "array", false, "names"), ("source", "string", false, "calendar, screenshot, manual, agent"), ("external_id", "string", false, "stable id from the source")]) { m, a, ctx in
            guard let start = Dates.parse(a["start"]?.string) else { throw MossError("start must be a date like 2026-12-07T14:00") }
            let end = Dates.parse(a["end"]?.string) ?? start.addingTimeInterval(1800)
            let title = a["title"]?.string ?? "Meeting"
            let attendees = a["attendees"]?.stringArray ?? []
            let source = a["source"]?.string ?? (ctx.actor == .agent ? "agent" : "manual")
            let external = a["external_id"]?.string ?? Text.hash("\(title.lowercased())|\(Dates.format(start))", length: 10)
            if let existing = m.index.meeting(source: source, externalID: external) {
                let before = existing
                try m.rewriteFrontMatter(existing.path) { fm in
                    fm.setString("title", title); fm["start"] = Dates.format(start); fm["end"] = Dates.format(end)
                    fm.setList("attendees", attendees.isEmpty ? before.attendees : attendees)
                }
                return CommandResult(output: ["id": .string(existing.id), "path": .string(existing.path), "created": false],
                                     message: "meeting updated  \(title)", inverse: Invocation("meeting.update", try m.meetingArgs(before)), changed: [existing.path])
            }
            let id = Text.newID()
            let path = m.vault.uniquePath(folder: "meetings", base: "\(Dates.day(start))-\(Text.slug(title))")
            var fm = FrontMatter()
            fm["id"] = id; fm["kind"] = "meeting"; fm.setString("title", title)
            fm["start"] = Dates.format(start); fm["end"] = Dates.format(end)
            fm.setList("attendees", attendees); fm["source"] = source; fm.setString("external_id", external)
            fm["created"] = Dates.format(ctx.now)
            try m.write(path, fm.rendered)
            return CommandResult(output: ["id": .string(id), "path": .string(path), "created": true], message: "meeting added  \(Dates.clock(start)) \(title)",
                                 inverse: Invocation("meeting.delete", ["id": .string(id)]), changed: [path])
        }

        register("meeting.list", "Meetings in a date range (default: today).", args: [("date", "date", false, "a day"), ("from", "date", false, "start"), ("to", "date", false, "end")], mutates: false) { m, a, ctx in
            let cal = Calendar.current
            let day = Dates.parse(a["date"]?.string) ?? ctx.now
            let from = Dates.parse(a["from"]?.string) ?? cal.startOfDay(for: day)
            let to = Dates.parse(a["to"]?.string) ?? cal.date(byAdding: .day, value: 1, to: from)!
            let list = m.index.meetings(from: from, to: to)
            return CommandResult(output: try JSON.from(list), message: list.isEmpty ? "no meetings" : list.map { "\($0.id)  \(Dates.clock($0.start))–\(Dates.clock($0.end))  \($0.title)" }.joined(separator: "\n"))
        }

        register("meeting.update", "Change a meeting's title, time or attendees. Your notes in it are untouched.",
                 args: [("id", "string", true, "meeting"), ("title", "string", false, ""), ("start", "date", false, ""), ("end", "date", false, ""), ("attendees", "array", false, "")]) { m, a, _ in
            guard let mt = m.index.meeting(id: a["id"]?.string ?? "") ?? (try? m.resolveNote(a["id"])).flatMap({ m.index.meeting(id: $0.id) }) else { throw MossError.notFound("meeting") }
            let before = try m.meetingArgs(mt)
            try m.rewriteFrontMatter(mt.path) { fm in
                if let t = a["title"]?.string { fm.setString("title", t) }
                if let s = Dates.parse(a["start"]?.string) { fm["start"] = Dates.format(s) }
                if let e = Dates.parse(a["end"]?.string) { fm["end"] = Dates.format(e) }
                if let at = a["attendees"], at != .null { fm.setList("attendees", at.stringArray) }
            }
            return CommandResult(output: ["id": .string(mt.id)], message: "meeting updated  \(a["title"]?.string ?? mt.title)",
                                 inverse: Invocation("meeting.update", before), changed: [mt.path])
        }

        register("meeting.delete", "Delete a meeting (moved to trash; undoable).", args: [("id", "string", true, "meeting")]) { m, a, ctx in
            guard let mt = m.index.meeting(id: a["id"]?.string ?? "") else { throw MossError.notFound("meeting") }
            if ctx.actor.isAI, mt.hasNotes { throw MossError("This meeting has notes you wrote; only you can delete it.") }
            let trashed = try m.vault.trash(mt.path)
            try m.index.remove(path: mt.path)
            return CommandResult(output: ["id": .string(mt.id)], message: "meeting deleted  \(mt.title)",
                                 inverse: Invocation("note.restore", ["from": .string(trashed), "to": .string(mt.path)]), changed: [mt.path])
        }

        register("meeting.note", "The meeting's note file (meeting notes live in the meeting's own file).", args: [("id", "string", true, "meeting")], mutates: false) { m, a, _ in
            guard let mt = m.index.meeting(id: a["id"]?.string ?? "") else { throw MossError.notFound("meeting") }
            return CommandResult(output: ["id": .string(mt.id), "path": .string(mt.path), "absolute_path": .string(m.vault.url(mt.path).path)], message: m.vault.url(mt.path).path)
        }
    }

    func meetingArgs(_ mt: Meeting) throws -> JSON {
        ["id": .string(mt.id), "title": .string(mt.title), "start": .string(Dates.format(mt.start)), "end": .string(Dates.format(mt.end)),
         "attendees": .array(mt.attendees.map(JSON.string))]
    }

    // MARK: - People and topics

    @discardableResult
    func createEntity(kind: NoteKind, name: String, aliases: [String], author: Author, now: Date) throws -> (id: String, path: String) {
        let folder = kind == .person ? "people" : "topics"
        let path = vault.uniquePath(folder: folder, base: Text.slug(name))
        var fm = FrontMatter()
        let id = Text.newID()
        fm["id"] = id; fm["kind"] = kind.rawValue; fm.setString("name", name)
        fm.setList("aliases", aliases.filter { $0.lowercased() != name.lowercased() })
        fm["created"] = Dates.format(now)
        if author != .you { fm["author"] = author.rawValue }
        try write(path, fm.rendered)
        try index.reindexLinksAfterEntityChange()
        return (id, path)
    }

    private func registerEntities() {
        for kind in [NoteKind.person, .topic] {
            let noun = kind.rawValue
            register("\(noun).create", "Create a \(noun) (a small Markdown file in \(kind == .person ? "people" : "topics")/).",
                     args: [("name", "string", true, "name"), ("aliases", "array", false, "other names, e.g. Priya S.")]) { m, a, ctx in
                let name = a["name"]?.string ?? ""
                if let e = m.index.entity(alias: name, kind: kind) { throw MossError("\(e.name) already exists (\(e.path))") }
                let r = try m.createEntity(kind: kind, name: name, aliases: a["aliases"]?.stringArray ?? [], author: m.author(for: ctx.actor), now: ctx.now)
                return CommandResult(output: ["id": .string(r.id), "path": .string(r.path)], message: "\(noun) created  \(name)",
                                     inverse: Invocation("note.trash", ["id": .string(r.id)]), changed: [r.path])
            }
            register("\(noun).list", "List \(noun == "person" ? "people" : "topics").", mutates: false) { m, _, _ in
                let list = m.index.entities(kind: kind)
                return CommandResult(output: try JSON.from(list), message: list.map { "\($0.id)  \($0.name)  (\($0.aliases.joined(separator: ", ")))" }.joined(separator: "\n"))
            }
        }

        register("person.alias", "Add (or remove) another name for a person, so screenshots and jots find them.",
                 args: [("person", "string", true, "person"), ("alias", "string", true, "e.g. Priya S."), ("remove", "bool", false, "remove instead")]) { m, a, _ in
            let e = try m.resolveEntity(a["person"], kind: nil)
            let alias = a["alias"]?.string ?? ""
            let remove = a["remove"]?.bool ?? false
            guard let text = m.vault.read(e.path), FrontMatter.split(text).0 != nil else { throw MossError("\(e.path) has no front matter to hold aliases") }
            try m.rewriteFrontMatter(e.path) { fm in
                var list = fm.list("aliases")
                if remove { list.removeAll { $0.lowercased() == alias.lowercased() } } else if !list.contains(alias) { list.append(alias) }
                fm.setList("aliases", list)
            }
            try m.index.reindexLinksAfterEntityChange()
            return CommandResult(output: ["id": .string(e.id)], message: "\(remove ? "removed" : "added") alias \(alias) for \(e.name)",
                                 inverse: Invocation("person.alias", ["person": .string(e.id), "alias": .string(alias), "remove": .bool(!remove)]), changed: [e.path])
        }

        register("topic.merge", "Merge one topic into another: the old name becomes an alias.", args: [("from", "string", true, "topic to fold in"), ("into", "string", true, "topic to keep")]) { m, a, ctx in
            let from = try m.resolveEntity(a["from"], kind: .topic), into = try m.resolveEntity(a["into"], kind: .topic)
            if ctx.actor.isAI, from.author == .you { throw MossError("\(from.name) was written by you; only you can merge it away.") }
            let intoBefore = m.vault.read(into.path) ?? ""
            try m.rewriteFrontMatter(into.path) { fm in
                var list = fm.list("aliases")
                for al in [from.name, from.slug] + from.aliases where !list.contains(where: { $0.lowercased() == al.lowercased() }) { list.append(al) }
                fm.setList("aliases", list)
            }
            let trashed = try m.vault.trash(from.path)
            try m.index.remove(path: from.path)
            try m.index.reindexLinksAfterEntityChange()
            return CommandResult(output: ["into": .string(into.id)], message: "merged \(from.name) into \(into.name)",
                                 inverse: Invocation("topic.unmerge", ["into_path": .string(into.path), "into_text": .string(intoBefore), "from_trash": .string(trashed), "from_path": .string(from.path)]),
                                 changed: [from.path, into.path])
        }

        register("topic.unmerge", "Undo a merge.", args: [("into_path", "string", true, ""), ("into_text", "string", true, ""), ("from_trash", "string", true, ""), ("from_path", "string", true, "")], hidden: true) { m, a, _ in
            try m.write(a["into_path"]?.string ?? "", a["into_text"]?.string ?? "")
            let to = a["from_path"]?.string ?? ""
            try m.vault.move(a["from_trash"]?.string ?? "", to: to)
            try m.index.update(path: to)
            try m.index.reindexLinksAfterEntityChange()
            return CommandResult(output: .null, message: "unmerged \(to)", changed: [to])
        }

        register("link.suggest", "Suggest that a note is about a person or topic. Shown in green until you accept or dismiss it.",
                 args: [("note", "string", true, "note"), ("to", "string", true, "person or topic"), ("confidence", "number", false, "0–1"), ("reason", "string", false, "one line why")]) { m, a, ctx in
            let n = try m.resolveNote(a["note"])
            let e = try m.resolveEntity(a["to"], kind: nil)
            var side = m.vault.sidecar(n.id)
            let before = side
            let pref = "don't link \(e.name.lowercased()) to \(n.id)"
            if m.vault.garden().preferences.contains(pref) { throw MossError("You asked Moss not to make this link.") }
            if m.index.links(from: n.id).contains(where: { $0.to == e.id && $0.status == .accepted }) {
                return CommandResult(output: ["existing": true], message: "already linked")
            }
            side.links.removeAll { $0.to == e.id }
            side.links.append(.init(to: e.id, origin: ctx.actor.isAI ? .moss : .you, confidence: a["confidence"]?.double ?? 0.7,
                                    status: ctx.actor.isAI ? .suggested : .accepted, reason: a["reason"]?.string ?? ctx.reason))
            try m.vault.saveSidecar(n.id, side)
            try m.index.update(path: n.path)
            return CommandResult(output: ["note": .string(n.id), "to": .string(e.id)], message: "linked \(e.kind == .person ? "@" : "#")\(e.slug)",
                                 inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
        }

        for (verb, status) in [("accept", LinkStatus.accepted), ("dismiss", LinkStatus.dismissed)] {
            register("link.\(verb)", "\(verb.capitalized) a suggested link.", args: [("note", "string", true, "note"), ("to", "string", true, "person or topic")]) { m, a, ctx in
                let n = try m.resolveNote(a["note"])
                let e = try m.resolveEntity(a["to"], kind: nil)
                var side = m.vault.sidecar(n.id)
                let before = side
                if let i = side.links.firstIndex(where: { $0.to == e.id }) { side.links[i].status = status }
                else { side.links.append(.init(to: e.id, origin: .you, confidence: 1, status: status, reason: nil)) }
                try m.vault.saveSidecar(n.id, side)
                if status == .dismissed, ctx.actor.isHuman {
                    var g = m.vault.garden()
                    let pref = "don't link \(e.name.lowercased()) to \(n.id)"
                    if !g.preferences.contains(pref) { g.preferences.append(pref); try m.vault.saveGarden(g) }
                }
                try m.index.update(path: n.path)
                return CommandResult(output: ["note": .string(n.id), "to": .string(e.id), "status": .string(status.rawValue)], message: "\(verb)ed link to \(e.name)",
                                     inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
            }
        }
    }

    // MARK: - Promises

    private func registerPromises() {
        register("promise.list", "Promises, grouped by when.", args: [("status", "string", false, "open (default), done, all, suggested"), ("due", "string", false, "today, week, someday")], mutates: false) { m, a, ctx in
            let status = a["status"]?.string ?? "open"
            var list = status == "all" ? m.index.promises() : m.index.promises(status: status == "open" ? [.open, .suggested] : [PromiseStatus(rawValue: status) ?? .open])
            if status == "open" { list = list.filter { $0.status == .open || $0.status == .suggested } }
            if let due = a["due"]?.string.flatMap(DueBucket.init(rawValue:)) { list = list.filter { Today.bucket(for: $0, now: ctx.now) == due } }
            return CommandResult(output: try JSON.from(list), message: list.isEmpty ? "no promises" : list.map {
                "\($0.id)  \($0.status == .suggested ? "(suggested) " : "")\($0.text)  · \(Today.bucket(for: $0, now: ctx.now).rawValue)"
            }.joined(separator: "\n"))
        }

        register("promise.suggest", "Suggest a promise found in a note. It shows in green until you confirm it.",
                 args: [("note", "string", true, "source note"), ("text", "string", true, "the commitment"), ("owner", "string", false, "me or them"),
                        ("counterpart", "string", false, "person"), ("due", "string", false, "today, week, someday or a date"), ("line", "int", false, "source line")]) { m, a, ctx in
            let n = try m.resolveNote(a["note"])
            let text = a["text"]?.string ?? ""
            let pid = Promises.id(noteID: n.id, text: text)
            if m.index.promise(id: pid) != nil { return CommandResult(output: ["id": .string(pid), "existing": true], message: "already tracked") }
            var side = m.vault.sidecar(n.id)
            let before = side
            var (due, bucket) = Syntax.due(in: text + " " + (a["due"]?.string ?? ""), now: n.created)
            if let b = a["due"]?.string.flatMap(DueBucket.init(rawValue:)) { bucket = b; if b == .today { due = Calendar.current.startOfDay(for: ctx.now) } }
            if let d = Dates.parse(a["due"]?.string) { due = d }
            let p = Promise(id: pid, noteID: n.id, text: text, line: a["line"]?.int ?? -1, owner: PromiseOwner(rawValue: a["owner"]?.string ?? "me") ?? .me,
                            counterpart: a["counterpart"]?.string, due: due, bucket: bucket, status: ctx.actor.isAI ? .suggested : .open,
                            origin: m.author(for: ctx.actor), snoozedUntil: nil, created: ctx.now, completed: nil, isTaskBox: false)
            side.promises.append(p)
            try m.vault.saveSidecar(n.id, side)
            try m.index.update(path: n.path)
            return CommandResult(output: ["id": .string(pid)], message: "promise: \(text)",
                                 inverse: Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(before)]), changed: [n.path])
        }

        func setStatus(_ name: String, _ summary: String, _ status: PromiseStatus, actors: [Actor] = everyone) {
            register(name, summary, args: [("id", "string", true, "promise id"), ("until", "date", false, "snooze until (default tomorrow)")], actors: actors) { m, a, ctx in
                guard let p = m.index.promise(id: a["id"]?.string ?? "") else { throw MossError.notFound("promise \(a["id"]?.string ?? "")") }
                return try m.applyPromiseStatus(p, status, until: Dates.parse(a["until"]?.string), ctx: ctx)
            }
        }
        setStatus("promise.done", "Mark a promise done. Only a task box you wrote is ever ticked in the file; nothing else changes.", .done)
        setStatus("promise.reopen", "Reopen a promise.", .open)
        setStatus("promise.snooze", "Snooze a promise (to tomorrow by default).", .snoozed)
        setStatus("promise.dismiss", "Dismiss a promise (it is not one).", .dismissed)
        setStatus("promise.accept", "Confirm a suggested promise.", .open)
    }

    func applyPromiseStatus(_ p: Promise, _ status: PromiseStatus, until: Date?, ctx: CommandContext) throws -> CommandResult {
        guard let n = index.note(id: p.noteID) else { throw MossError.notFound("note for promise") }
        let previous = p.status
        var side = vault.sidecar(n.id)
        let sideBefore = side
        var changed = [n.path]
        if p.isTaskBox && (status == .done || (status == .open && previous == .done)) {
            guard ctx.actor.isHuman else { throw MossError("Ticking a task box changes your text; only you can do that.") }
            guard let text = vault.read(n.path) else { throw MossError.notFound(n.path) }
            let (fm, body) = FrontMatter.split(text)
            guard let newBody = Syntax.settingTaskBox(body, line: p.line, done: status == .done) else { throw MossError("Could not find the task box on line \(p.line + 1)") }
            try vault.write(n.path, (fm?.rendered ?? "") + newBody)
            side.overlays[p.id] = nil
        } else if let i = side.promises.firstIndex(where: { $0.id == p.id }) {
            side.promises[i].status = status
            side.promises[i].completed = status == .done ? ctx.now : nil
            side.promises[i].snoozedUntil = status == .snoozed ? (until ?? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: ctx.now))) : nil
        } else {
            side.overlays[p.id] = Sidecar.Overlay(status: status, snoozedUntil: status == .snoozed ? (until ?? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: ctx.now))) : nil,
                                                  completed: status == .done ? ctx.now : nil, bucket: nil)
        }
        try vault.saveSidecar(n.id, side)
        try index.update(path: n.path)
        changed.append(".moss/sidecar/\(n.id).json")
        let inverse: Invocation
        if p.isTaskBox && (status == .done || previous == .done) {
            inverse = Invocation(previous == .done ? "promise.done" : "promise.reopen", ["id": .string(p.id)])
        } else {
            inverse = Invocation("sidecar.restore", ["id": .string(n.id), "sidecar": try JSON.from(sideBefore)])
        }
        let verb = ["done": "done", "open": "reopened", "snoozed": "snoozed", "dismissed": "dismissed"][status.rawValue] ?? status.rawValue
        return CommandResult(output: ["id": .string(p.id), "status": .string(status.rawValue)], message: "\(verb): \(p.text)", inverse: inverse, changed: changed)
    }

    // MARK: - System

    private func registerSystem() {
        register("today.show", "Everything on the Today page, as data.", args: [("date", "date", false, "a day; default now")], mutates: false) { m, a, ctx in
            let now = Dates.parse(a["date"]?.string) ?? ctx.now
            let t = Today.build(m, now: now)
            return CommandResult(output: try JSON.from(t), message: t.plainText)
        }

        register("today.resurface", "Pick an old note to show on Today, with a one-line reason.",
                 args: [("note", "string", true, "note"), ("quote", "string", false, "the line to show"), ("reason", "string", true, "why today")]) { m, a, ctx in
            let n = try m.resolveNote(a["note"])
            var g = m.vault.garden()
            let before = g.resurfaced
            g.resurfaced = .init(noteID: n.id, quote: a["quote"]?.string ?? Today.quote(from: n), reason: a["reason"]?.string ?? "", day: Dates.day(ctx.now), by: ctx.actor.rawValue)
            try m.vault.saveGarden(g)
            return CommandResult(output: ["note": .string(n.id)], message: "resurfaced \(n.title)",
                                 inverse: Invocation("garden.restore", ["resurfaced": try JSON.from(before)]), changed: [".moss/sidecar/_garden.json"])
        }

        register("garden.restore", "Restore resurfacing state.", args: [("resurfaced", "object", false, "")], hidden: true) { m, a, _ in
            var g = m.vault.garden()
            g.resurfaced = (a["resurfaced"] == nil || a["resurfaced"] == .null) ? nil : try a["resurfaced"]!.decode(GardenState.Resurfaced.self)
            try m.vault.saveGarden(g)
            return CommandResult(output: .null, message: "restored resurfacing", changed: [".moss/sidecar/_garden.json"])
        }

        register("log.list", "The action log, newest first.", args: [("limit", "int", false, "default 20"), ("actor", "string", false, "only this actor")], mutates: false) { m, a, _ in
            var entries = m.log.entries(limit: 5000)
            if let actor = a["actor"]?.string { entries = entries.filter { $0.actor.rawValue == actor } }
            entries = Array(entries.prefix(a["limit"]?.int ?? 20))
            return CommandResult(output: try JSON.from(entries), message: entries.map {
                "\($0.id)  \(Dates.clock($0.time))  \($0.actor.rawValue.padding(toLength: 6, withPad: " ", startingAt: 0))  \($0.summary)\($0.undone ? "  (undone)" : "")\($0.reason.map { "  · \($0)" } ?? "")"
            }.joined(separator: "\n"))
        }

        register("undo", "Undo a logged action (the latest one if no id is given).", args: [("id", "string", false, "log id"), ("ai_only", "bool", false, "latest AI action")], mutates: false) { m, a, ctx in
            let e = try await m.undo(a["id"]?.string, actor: ctx.actor, onlyAI: a["ai_only"]?.bool ?? false)
            return CommandResult(output: ["undid": .string(e.undoes ?? ""), "entry": .string(e.id)], message: e.summary)
        }

        register("reindex", "Rebuild the index from the files. Always safe; the files are the truth.", mutates: false) { m, _, _ in
            let start = Date()
            try m.index.reindex()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return CommandResult(output: ["notes": .number(Double(m.index.count())), "ms": .number(Double(ms)), "digest": .string(m.index.digest())],
                                 message: "reindexed \(m.index.count()) files in \(ms) ms  (digest \(m.index.digest()))")
        }

        register("profile.use", "Switch between the Work and Home profile.", args: [("profile", "string", true, "work or home")], actors: humans) { m, a, _ in
            guard let p = Profile(rawValue: a["profile"]?.string ?? "") else { throw MossError("profile must be work or home") }
            var c = m.config
            let before = c.profile
            c.profile = p
            try m.saveConfig(c)
            return CommandResult(output: ["profile": .string(p.rawValue), "provider": .string(c.effectiveProvider.rawValue)],
                                 message: "profile \(p.rawValue) · AI: \(c.effectiveProvider.label)", inverse: Invocation("profile.use", ["profile": .string(before.rawValue)]))
        }
    }
}

extension Index {
    /// After people or topics change, re-resolve every typed link (cheap: links are small).
    func reindexLinksAfterEntityChange() throws {
        try db.exec("""
        UPDATE links SET to_id = (SELECT a.entity_id FROM aliases a JOIN entities e ON e.id = a.entity_id
            WHERE a.alias = links.to_key AND e.kind = links.kind LIMIT 1)
        WHERE to_key IS NOT NULL;
        """)
    }
}
