import Foundation

public struct Invocation: Codable, Sendable, Hashable {
    public var command: String
    public var args: JSON
    public init(_ command: String, _ args: JSON = [:]) { self.command = command; self.args = args }
}

/// One line of `.moss/log/YYYY-MM.jsonl`: who did what, why, and how to take it back.
public struct ActionEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var time: Date
    public var actor: Actor
    public var process: String?
    public var command: String
    public var args: JSON
    public var inverse: Invocation?
    public var reason: String?
    public var summary: String
    public var undoes: String?          // set on the entry that records an undo
    public var undone: Bool = false     // computed when reading

    enum CodingKeys: String, CodingKey { case id, time, actor, process, command, args, inverse, reason, summary, undoes }
}

public final class ActionLog: @unchecked Sendable {
    let dir: URL
    private let lock = NSLock()

    init(dir: URL) { self.dir = dir }

    private func fileURL(for date: Date) -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM"
        return dir.appendingPathComponent("\(f.string(from: date)).jsonl")
    }

    func append(_ entry: ActionEntry) throws {
        lock.lock(); defer { lock.unlock() }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try enc.encode(entry); line.append(0x0A)
        let url = fileURL(for: entry.time)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: line)
        } else {
            try line.write(to: url)
        }
    }

    /// All entries, newest first, with `undone` filled in.
    public func entries(limit: Int = .max) -> [ActionEntry] {
        lock.lock(); defer { lock.unlock() }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var all: [ActionEntry] = []
        for f in files {
            guard let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if let e = try? dec.decode(ActionEntry.self, from: Data(line.utf8)) { all.append(e) }
            }
        }
        let undone = Set(all.compactMap(\.undoes))
        var out: [ActionEntry] = []
        for var e in all.reversed() {
            e.undone = undone.contains(e.id)
            out.append(e)
            if out.count >= limit { break }
        }
        return out
    }

    func newID() -> String {
        let existing = Set(entries(limit: 5000).map(\.id))
        var id = Text.shortLogID()
        while existing.contains(id) { id = Text.shortLogID() + Text.shortLogID().prefix(1) }
        return id
    }
}
