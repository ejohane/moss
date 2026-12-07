import Foundation

public enum NoteKind: String, Codable, Sendable, CaseIterable {
    case jot, note, meeting, person, topic
}

/// Who wrote a piece of text. Only `you` is ever treated as the stone.
public enum Author: String, Codable, Sendable {
    case you, moss, agent
}

/// Who is performing a command. Permissions are checked against this, in code.
public enum Actor: String, Codable, Sendable, CaseIterable {
    case you        // a person, in the app
    case cli        // a person at a terminal
    case agent      // another AI driving Moss through the CLI
    case moss       // the gardener (Moss's own AI)
    case system     // calendar sync, file watcher, reindex

    public var isAI: Bool { self == .agent || self == .moss }
    public var isHuman: Bool { self == .you || self == .cli }
}

public struct Note: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var kind: NoteKind
    public var title: String
    public var path: String          // relative to the vault root
    public var created: Date
    public var modified: Date
    public var author: Author
    public var body: String
    public var words: Int

    public init(id: String, kind: NoteKind, title: String, path: String, created: Date, modified: Date, author: Author, body: String) {
        self.id = id; self.kind = kind; self.title = title; self.path = path
        self.created = created; self.modified = modified; self.author = author; self.body = body
        self.words = Text.wordCount(body)
    }
}

public struct Entity: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var kind: NoteKind   // .person or .topic
    public var name: String
    public var slug: String
    public var aliases: [String]
    public var path: String
    public var author: Author
}

public struct Meeting: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var attendees: [String]
    public var source: String       // calendar, screenshot, manual, agent
    public var externalID: String?
    public var path: String
    public var hasNotes: Bool

    enum CodingKeys: String, CodingKey { case id, title, start, end, attendees, source, externalID = "external_id", path, hasNotes = "has_notes" }
}

public enum PromiseStatus: String, Codable, Sendable { case open, done, snoozed, dismissed, suggested }
public enum PromiseOwner: String, Codable, Sendable { case me, them }
public enum DueBucket: String, Codable, Sendable, CaseIterable { case today, week, someday }

public struct Promise: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var noteID: String
    public var text: String
    public var line: Int
    public var owner: PromiseOwner
    public var counterpart: String?
    public var due: Date?
    public var bucket: DueBucket
    public var status: PromiseStatus
    public var origin: Author          // you typed it, or moss suggested it
    public var snoozedUntil: Date?
    public var created: Date
    public var completed: Date?
    public var isTaskBox: Bool

    enum CodingKeys: String, CodingKey {
        case id, noteID = "note_id", text, line, owner, counterpart, due, bucket, status, origin
        case snoozedUntil = "snoozed_until", created, completed, isTaskBox = "task_box"
    }
}

public enum LinkOrigin: String, Codable, Sendable { case you, attendance, moss }
public enum LinkStatus: String, Codable, Sendable { case accepted, suggested, dismissed }

public struct Link: Sendable, Hashable, Codable {
    public var from: String
    public var to: String
    public var origin: LinkOrigin
    public var confidence: Double
    public var status: LinkStatus
}

public enum Text {
    public static func wordCount(_ s: String) -> Int {
        var count = 0
        s.enumerateSubstrings(in: s.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }

    public static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US")).lowercased()
        var out = ""
        var lastDash = false
        for ch in folded {
            if ch.isLetter || ch.isNumber { out.append(ch); lastDash = false }
            else if !lastDash, !out.isEmpty { out.append("-"); lastDash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "untitled" : String(out.prefix(60))
    }

    /// Stable short hash (FNV-1a 64) rendered in base36.
    public static func hash(_ s: String, length: Int = 8) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        let str = String(h, radix: 36)
        return String(str.prefix(length)).padding(toLength: length, withPad: "0", startingAt: 0)
    }

    public static func newID() -> String {
        let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
        return String((0..<10).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    public static func shortLogID() -> String {
        let alphabet = Array("0123456789abcdef")
        return String((0..<4).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    /// Title: front matter title, first `# ` heading, or the first line.
    public static func title(body: String, fallback: String) -> String {
        for raw in body.split(separator: "\n", omittingEmptySubsequences: true).prefix(8) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# ") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        }
        if let first = body.split(separator: "\n", omittingEmptySubsequences: true).first {
            let t = first.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#-*> "))
            if !t.isEmpty { return t.count > 80 ? String(t.prefix(77)) + "…" : t }
        }
        return fallback
    }
}

public enum Dates {
    nonisolated(unsafe) public static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    public static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    public static func format(_ d: Date) -> String { iso.string(from: d) }

    public static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HHmm"
        return f.string(from: d)
    }

    public static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    public static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "H:mm"
        return f.string(from: d)
    }
}
