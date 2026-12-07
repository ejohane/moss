import Foundation

/// SQLite projection of the files plus the sidecar. Disposable: `reindex` rebuilds it byte-for-byte from disk.
public final class Index: @unchecked Sendable {
    let db: SQLiteDB
    let vault: Vault
    static let schemaVersion = 3

    init(vault: Vault) throws {
        self.vault = vault
        self.db = try SQLiteDB(path: vault.indexURL.path)
        let v = (try? db.query("PRAGMA user_version").first?["user_version"]?.int) ?? 0
        if v != Self.schemaVersion { try createSchema() }
    }

    func createSchema() throws {
        try db.exec("""
        DROP TABLE IF EXISTS notes; DROP TABLE IF EXISTS notes_fts; DROP TABLE IF EXISTS entities;
        DROP TABLE IF EXISTS aliases; DROP TABLE IF EXISTS links; DROP TABLE IF EXISTS meetings; DROP TABLE IF EXISTS promises;
        CREATE TABLE notes(id TEXT PRIMARY KEY, path TEXT UNIQUE, kind TEXT, title TEXT, created REAL, modified REAL,
            author TEXT, words INTEGER, body TEXT, meeting_id TEXT, important INTEGER DEFAULT 0);
        CREATE INDEX notes_kind ON notes(kind, created);
        CREATE VIRTUAL TABLE notes_fts USING fts5(id UNINDEXED, title, body, tokenize='porter unicode61');
        CREATE TABLE entities(id TEXT PRIMARY KEY, kind TEXT, name TEXT, slug TEXT, path TEXT, author TEXT, description TEXT);
        CREATE TABLE aliases(alias TEXT, entity_id TEXT);
        CREATE INDEX aliases_alias ON aliases(alias);
        CREATE TABLE links(from_id TEXT, to_id TEXT, to_key TEXT, kind TEXT, origin TEXT, confidence REAL, status TEXT, reason TEXT);
        CREATE INDEX links_from ON links(from_id); CREATE INDEX links_to ON links(to_id);
        CREATE TABLE meetings(id TEXT PRIMARY KEY, title TEXT, start REAL, end REAL, attendees TEXT, source TEXT,
            external_id TEXT, path TEXT, has_notes INTEGER);
        CREATE INDEX meetings_start ON meetings(start);
        CREATE TABLE promises(id TEXT PRIMARY KEY, note_id TEXT, text TEXT, line INTEGER, owner TEXT, counterpart TEXT,
            due REAL, bucket TEXT, status TEXT, origin TEXT, snoozed_until REAL, created REAL, completed REAL, task_box INTEGER);
        PRAGMA user_version = \(Self.schemaVersion);
        """)
    }

    // MARK: building

    /// Rebuilds everything from the files and sidecar. Deterministic for a given folder.
    public func reindex() throws {
        let paths = vault.markdownFiles()
        let loaded = paths.compactMap { vault.loadNote($0) }
        try db.transaction {
            try db.exec("DELETE FROM notes; DELETE FROM notes_fts; DELETE FROM entities; DELETE FROM aliases; DELETE FROM links; DELETE FROM meetings; DELETE FROM promises;")
            for (note, fm) in loaded where note.kind == .person || note.kind == .topic { try insertEntity(note, fm) }
            for (note, fm) in loaded { try insertNote(note, fm) }
        }
    }

    /// Re-reads one file after it changed on disk (or was written by a command).
    public func update(path: String) throws {
        guard let (note, fm) = vault.loadNote(path) else { try remove(path: path); return }
        try db.transaction {
            try deleteRows(noteID: note.id, path: path)
            if note.kind == .person || note.kind == .topic { try insertEntity(note, fm) }
            try insertNote(note, fm)
        }
    }

    public func remove(path: String) throws {
        let ids = try db.query("SELECT id FROM notes WHERE path = ?", [.text(path)]).compactMap { $0["id"]?.string }
        try db.transaction { for id in ids { try deleteRows(noteID: id, path: path) } }
    }

    private func deleteRows(noteID: String, path: String) throws {
        let ids = try db.query("SELECT id FROM notes WHERE path = ? OR id = ?", [.text(path), .text(noteID)]).compactMap { $0["id"]?.string }
        for id in Set(ids + [noteID]) {
            try db.run("DELETE FROM notes WHERE id = ?", [.text(id)])
            try db.run("DELETE FROM notes_fts WHERE id = ?", [.text(id)])
            try db.run("DELETE FROM links WHERE from_id = ?", [.text(id)])
            try db.run("DELETE FROM meetings WHERE id = ?", [.text(id)])
            try db.run("DELETE FROM promises WHERE note_id = ?", [.text(id)])
            if try !db.query("SELECT id FROM entities WHERE id = ?", [.text(id)]).isEmpty {
                try db.run("DELETE FROM entities WHERE id = ?", [.text(id)])
                try db.run("DELETE FROM aliases WHERE entity_id = ?", [.text(id)])
                try db.run("UPDATE links SET to_id = NULL WHERE to_id = ? AND to_key IS NOT NULL", [.text(id)])
            }
        }
    }

    private func insertEntity(_ note: Note, _ fm: FrontMatter?) throws {
        let name = fm?.string("name") ?? note.title
        let slug = (note.path as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")
        let desc = fm?.string("description")
        try db.run("INSERT OR REPLACE INTO entities VALUES(?,?,?,?,?,?,?)",
                   [.text(note.id), .text(note.kind.rawValue), .text(name), .text(slug), .text(note.path), .text(note.author.rawValue), .t(desc)])
        var keys = Set([name.lowercased(), slug.lowercased(), Text.slug(name)])
        if note.kind == .person, let first = name.split(separator: " ").first { keys.insert(first.lowercased()) }
        for a in fm?.list("aliases") ?? [] { keys.insert(a.lowercased()); keys.insert(Text.slug(a)) }
        for k in keys where !k.isEmpty { try db.run("INSERT INTO aliases VALUES(?, ?)", [.text(k), .text(note.id)]) }
        // Resolve any links that were waiting for this name.
        for k in keys {
            try db.run("UPDATE links SET to_id = ? WHERE to_id IS NULL AND to_key = ? AND kind = ?", [.text(note.id), .text(k), .text(note.kind.rawValue)])
        }
    }

    func resolve(alias: String, kind: NoteKind?) throws -> String? {
        let a = alias.lowercased()
        let rows = try db.query("SELECT a.entity_id, e.kind FROM aliases a JOIN entities e ON e.id = a.entity_id WHERE a.alias = ? OR a.alias = ?",
                                [.text(a), .text(Text.slug(a))])
        return rows.first { kind == nil || $0["kind"]?.string == kind!.rawValue }?["entity_id"]?.string
    }

    private func insertNote(_ note: Note, _ fm: FrontMatter?) throws {
        let meetingID = fm?.string("meeting")
        try db.run("INSERT OR REPLACE INTO notes VALUES(?,?,?,?,?,?,?,?,?,?,?)", [
            .text(note.id), .text(note.path), .text(note.kind.rawValue), .text(note.title), .d(note.created), .d(note.modified),
            .text(note.author.rawValue), .int(Int64(note.words)), .text(note.body), .t(meetingID), .int(Syntax.isImportant(note.body) ? 1 : 0)])
        try db.run("INSERT INTO notes_fts(id, title, body) VALUES(?,?,?)", [.text(note.id), .text(note.title), .text(note.body)])

        // Links you typed
        for m in Syntax.mentions(note.body) {
            try db.run("INSERT INTO links VALUES(?,?,?,?,?,?,?,?)", [.text(note.id), .t(try resolve(alias: m, kind: .person)), .text(m), .text("person"), .text("you"), .real(1), .text("accepted"), .null])
        }
        for t in Syntax.topics(note.body) {
            try db.run("INSERT INTO links VALUES(?,?,?,?,?,?,?,?)", [.text(note.id), .t(try resolve(alias: t, kind: .topic)), .text(t), .text("topic"), .text("you"), .real(1), .text("accepted"), .null])
        }

        // Meetings
        if note.kind == .meeting, let start = Dates.parse(fm?.string("start")) {
            let end = Dates.parse(fm?.string("end")) ?? start.addingTimeInterval(1800)
            let attendees = fm?.list("attendees") ?? []
            try db.run("INSERT OR REPLACE INTO meetings VALUES(?,?,?,?,?,?,?,?,?)", [
                .text(note.id), .text(note.title), .d(start), .d(end), .text((try? JSON.array(attendees.map(JSON.string)).encodedString(pretty: false)) ?? "[]"),
                .text(fm?.string("source") ?? "manual"), .t(fm?.string("external_id")), .text(note.path),
                .int(note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)])
            for a in attendees {
                let id = try resolve(alias: a, kind: .person)
                try db.run("INSERT INTO links VALUES(?,?,?,?,?,?,?,?)", [.text(note.id), .t(id), .text(Text.slug(a)), .text("person"), .text("attendance"), .real(1), .text("accepted"), .null])
            }
        }
        // Jots taken during a meeting link to its people too
        if let meetingID {
            try db.run("INSERT INTO links VALUES(?,?,?,?,?,?,?,?)", [.text(note.id), .text(meetingID), .null, .text("meeting"), .text("attendance"), .real(1), .text("accepted"), .null])
        }

        // Promises you wrote, with their status overlay from the sidecar
        let side = vault.sidecar(note.id)
        if note.author == .you || note.kind == .jot {
            for p in Syntax.promiseLines(note.body) {
                let pid = Promises.id(noteID: note.id, text: p.text)
                let (owner, counterpart) = Syntax.owner(of: p.text)
                let (due, bucket) = Syntax.due(in: p.text, now: note.created)
                let overlay = side.overlays[pid]
                var status: PromiseStatus = p.done ? .done : (overlay?.status ?? .open)
                if p.isTaskBox { status = p.done ? .done : (overlay?.status == .done ? .open : (overlay?.status ?? .open)) }
                let promise = Promise(id: pid, noteID: note.id, text: p.text, line: p.line, owner: owner, counterpart: counterpart,
                                      due: due, bucket: overlay?.bucket ?? bucket, status: status, origin: note.author == .you ? .you : note.author,
                                      snoozedUntil: overlay?.snoozedUntil, created: note.created, completed: overlay?.completed ?? (p.done ? note.modified : nil),
                                      isTaskBox: p.isTaskBox)
                try insertPromise(promise)
            }
        }
        // AI output from the sidecar
        for p in side.promises { try insertPromise(p) }
        for l in side.links {
            let kind = try db.query("SELECT kind FROM entities WHERE id = ?", [.text(l.to)]).first?["kind"]?.string ?? "person"
            try db.run("INSERT INTO links VALUES(?,?,?,?,?,?,?,?)", [.text(note.id), .text(l.to), .null, .text(kind), .text(l.origin.rawValue), .real(l.confidence), .text(l.status.rawValue), .t(l.reason)])
        }
    }

    private func insertPromise(_ p: Promise) throws {
        try db.run("INSERT OR REPLACE INTO promises VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [
            .text(p.id), .text(p.noteID), .text(p.text), .int(Int64(p.line)), .text(p.owner.rawValue), .t(p.counterpart),
            .d(p.due), .text(p.bucket.rawValue), .text(p.status.rawValue), .text(p.origin.rawValue), .d(p.snoozedUntil),
            .d(p.created), .d(p.completed), .int(p.isTaskBox ? 1 : 0)])
    }

    // MARK: reading

    private func note(from r: [String: SQLiteDB.Value]) -> Note {
        var n = Note(id: r["id"]?.string ?? "", kind: NoteKind(rawValue: r["kind"]?.string ?? "note") ?? .note,
                     title: r["title"]?.string ?? "", path: r["path"]?.string ?? "",
                     created: Date(timeIntervalSince1970: r["created"]?.double ?? 0),
                     modified: Date(timeIntervalSince1970: r["modified"]?.double ?? 0),
                     author: Author(rawValue: r["author"]?.string ?? "you") ?? .you, body: r["body"]?.string ?? "")
        n.words = r["words"]?.int ?? n.words
        return n
    }

    public func note(id: String) -> Note? {
        (try? db.query("SELECT * FROM notes WHERE id = ?", [.text(id)]).first).flatMap { $0.map(note(from:)) }
    }

    public func note(path: String) -> Note? {
        (try? db.query("SELECT * FROM notes WHERE path = ?", [.text(path)]).first).flatMap { $0.map(note(from:)) }
    }

    public func notes(kind: NoteKind? = nil, since: Date? = nil, until: Date? = nil, sortBy: String = "created", limit: Int = 500) -> [Note] {
        var sql = "SELECT * FROM notes WHERE 1=1"
        var args: [SQLiteDB.Value] = []
        if let kind { sql += " AND kind = ?"; args.append(.text(kind.rawValue)) }
        let col = sortBy == "modified" ? "modified" : "created"
        if let since { sql += " AND \(col) >= ?"; args.append(.d(since)) }
        if let until { sql += " AND \(col) < ?"; args.append(.d(until)) }
        sql += " ORDER BY \(col) DESC LIMIT \(limit)"
        return ((try? db.query(sql, args)) ?? []).map(note(from:))
    }

    public func count(kind: NoteKind? = nil) -> Int {
        if let kind { return (try? db.query("SELECT count(*) c FROM notes WHERE kind = ?", [.text(kind.rawValue)]).first?["c"]?.int) ?? 0 }
        return (try? db.query("SELECT count(*) c FROM notes").first?["c"]?.int) ?? 0
    }

    public struct SearchHit: Sendable, Codable, Hashable {
        public var note: Note
        public var snippet: String
    }

    public func search(_ query: String, limit: Int = 30) -> [SearchHit] {
        let terms = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { "\"\($0)\"*" }
        guard !terms.isEmpty else { return [] }
        let sql = """
        SELECT n.*, snippet(notes_fts, 2, '[', ']', '…', 12) AS snip FROM notes_fts f JOIN notes n ON n.id = f.id
        WHERE notes_fts MATCH ? ORDER BY bm25(notes_fts, 0, 5.0, 1.0) LIMIT \(limit)
        """
        let rows = (try? db.query(sql, [.text(terms.joined(separator: " "))])) ?? []
        return rows.map { SearchHit(note: note(from: $0), snippet: $0["snip"]?.string ?? "") }
    }

    public func entities(kind: NoteKind? = nil) -> [Entity] {
        var sql = "SELECT * FROM entities"
        var args: [SQLiteDB.Value] = []
        if let kind { sql += " WHERE kind = ?"; args.append(.text(kind.rawValue)) }
        sql += " ORDER BY name COLLATE NOCASE"
        let rows = (try? db.query(sql, args)) ?? []
        return rows.map { r in
            let id = r["id"]?.string ?? ""
            let aliases = ((try? db.query("SELECT alias FROM aliases WHERE entity_id = ?", [.text(id)])) ?? []).compactMap { $0["alias"]?.string }
            return Entity(id: id, kind: NoteKind(rawValue: r["kind"]?.string ?? "person") ?? .person, name: r["name"]?.string ?? "",
                          slug: r["slug"]?.string ?? "", aliases: aliases.sorted(), path: r["path"]?.string ?? "",
                          author: Author(rawValue: r["author"]?.string ?? "you") ?? .you)
        }
    }

    public func entity(id: String) -> Entity? { entities().first { $0.id == id } }

    public func entity(alias: String, kind: NoteKind? = nil) -> Entity? {
        guard let id = try? resolve(alias: alias, kind: kind) else { return nil }
        return entity(id: id)
    }

    public func meetings(from: Date, to: Date) -> [Meeting] {
        let rows = (try? db.query("SELECT * FROM meetings WHERE start >= ? AND start < ? ORDER BY start", [.d(from), .d(to)])) ?? []
        return rows.map(meeting(from:))
    }

    public func meeting(id: String) -> Meeting? {
        (try? db.query("SELECT * FROM meetings WHERE id = ?", [.text(id)]).first).flatMap { $0.map(meeting(from:)) }
    }

    public func meeting(source: String, externalID: String) -> Meeting? {
        (try? db.query("SELECT * FROM meetings WHERE source = ? AND external_id = ?", [.text(source), .text(externalID)]).first).flatMap { $0.map(meeting(from:)) }
    }

    private func meeting(from r: [String: SQLiteDB.Value]) -> Meeting {
        let attendees = (try? JSON.parse(r["attendees"]?.string ?? "[]").stringArray) ?? []
        return Meeting(id: r["id"]?.string ?? "", title: r["title"]?.string ?? "",
                       start: Date(timeIntervalSince1970: r["start"]?.double ?? 0), end: Date(timeIntervalSince1970: r["end"]?.double ?? 0),
                       attendees: attendees, source: r["source"]?.string ?? "manual", externalID: r["external_id"]?.string,
                       path: r["path"]?.string ?? "", hasNotes: (r["has_notes"]?.int ?? 0) == 1)
    }

    public func promises(status: [PromiseStatus]? = nil, noteID: String? = nil) -> [Promise] {
        var sql = "SELECT * FROM promises WHERE 1=1"
        var args: [SQLiteDB.Value] = []
        if let status { sql += " AND status IN (\(status.map { _ in "?" }.joined(separator: ",")))"; args += status.map { .text($0.rawValue) } }
        if let noteID { sql += " AND note_id = ?"; args.append(.text(noteID)) }
        sql += " ORDER BY COALESCE(due, 9e12), created"
        let rows = (try? db.query(sql, args)) ?? []
        return rows.map { r in
            Promise(id: r["id"]?.string ?? "", noteID: r["note_id"]?.string ?? "", text: r["text"]?.string ?? "", line: r["line"]?.int ?? 0,
                    owner: PromiseOwner(rawValue: r["owner"]?.string ?? "me") ?? .me, counterpart: r["counterpart"]?.string,
                    due: r["due"]?.double.map(Date.init(timeIntervalSince1970:)), bucket: DueBucket(rawValue: r["bucket"]?.string ?? "someday") ?? .someday,
                    status: PromiseStatus(rawValue: r["status"]?.string ?? "open") ?? .open, origin: Author(rawValue: r["origin"]?.string ?? "you") ?? .you,
                    snoozedUntil: r["snoozed_until"]?.double.map(Date.init(timeIntervalSince1970:)),
                    created: Date(timeIntervalSince1970: r["created"]?.double ?? 0),
                    completed: r["completed"]?.double.map(Date.init(timeIntervalSince1970:)), isTaskBox: (r["task_box"]?.int ?? 0) == 1)
        }
    }

    public func promise(id: String) -> Promise? { promises().first { $0.id == id || $0.id.hasPrefix(id) } }

    public struct LinkRow: Sendable, Codable, Hashable {
        public var from: String
        public var to: String?
        public var key: String?
        public var kind: String
        public var origin: LinkOrigin
        public var confidence: Double
        public var status: LinkStatus
        public var reason: String?
    }

    public func links(from noteID: String) -> [LinkRow] {
        linkRows("SELECT * FROM links WHERE from_id = ?", [.text(noteID)])
    }

    public func links(to entityID: String) -> [LinkRow] {
        linkRows("SELECT * FROM links WHERE to_id = ?", [.text(entityID)])
    }

    private func linkRows(_ sql: String, _ args: [SQLiteDB.Value]) -> [LinkRow] {
        ((try? db.query(sql, args)) ?? []).map { r in
            LinkRow(from: r["from_id"]?.string ?? "", to: r["to_id"]?.string, key: r["to_key"]?.string, kind: r["kind"]?.string ?? "person",
                    origin: LinkOrigin(rawValue: r["origin"]?.string ?? "you") ?? .you, confidence: r["confidence"]?.double ?? 1,
                    status: LinkStatus(rawValue: r["status"]?.string ?? "accepted") ?? .accepted, reason: r["reason"]?.string)
        }
    }

    /// Notes linked to an entity (typed, attended or accepted), newest first.
    public func notes(linkedTo entityID: String, includeSuggested: Bool = false, limit: Int = 50) -> [Note] {
        let statuses = includeSuggested ? "('accepted','suggested')" : "('accepted')"
        let sql = """
        SELECT DISTINCT n.* FROM links l JOIN notes n ON n.id = l.from_id
        WHERE l.to_id = ? AND l.status IN \(statuses) ORDER BY n.created DESC LIMIT \(limit)
        """
        return ((try? db.query(sql, [.text(entityID)])) ?? []).map(note(from:))
    }

    public func jots(forMeeting id: String) -> [Note] {
        ((try? db.query("SELECT * FROM notes WHERE meeting_id = ? ORDER BY created", [.text(id)])) ?? []).map(note(from:))
    }

    /// A digest of the whole index, used to prove that reindex is deterministic.
    public func digest() -> String {
        var parts: [String] = []
        for (table, order) in [("notes", "id"), ("entities", "id"), ("aliases", "alias, entity_id"), ("links", "from_id, to_key, to_id, origin"),
                               ("meetings", "id"), ("promises", "id")] {
            let rows = (try? db.query("SELECT * FROM \(table) ORDER BY \(order)")) ?? []
            for r in rows {
                parts.append(table + ":" + r.keys.sorted().filter { $0 != "modified" }.map { "\($0)=\(r[$0]?.string ?? r[$0]?.double.map { String($0) } ?? "∅")" }.joined(separator: "|"))
            }
        }
        return Text.hash(parts.joined(separator: "\n"), length: 12)
    }
}
