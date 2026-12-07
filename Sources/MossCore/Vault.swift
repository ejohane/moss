import Foundation

/// The folder of Markdown files. Nothing else in Moss touches the disk.
public final class Vault: @unchecked Sendable {
    public let root: URL
    public let mossDir: URL
    let lock = NSRecursiveLock()
    private var idsCache: [String: String]?

    public static let folders = ["jots", "notes", "meetings", "people", "topics"]

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        self.mossDir = self.root.appendingPathComponent(".moss", isDirectory: true)
        let fm = FileManager.default
        for dir in Self.folders { try fm.createDirectory(at: self.root.appendingPathComponent(dir), withIntermediateDirectories: true) }
        for dir in ["sidecar", "log", "trash", "inbox"] { try fm.createDirectory(at: mossDir.appendingPathComponent(dir), withIntermediateDirectories: true) }
    }

    public func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    var indexURL: URL { mossDir.appendingPathComponent("index.sqlite") }
    var idsURL: URL { mossDir.appendingPathComponent("ids.json") }
    public var configURL: URL { mossDir.appendingPathComponent("config.toml") }

    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    public func read(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: url(path).path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func write(_ path: String, _ text: String) throws {
        let u = url(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u, options: .atomic)
    }

    public func move(_ from: String, to: String) throws {
        let dest = url(to)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(from), to: dest)
        lock.lock(); defer { lock.unlock() }
        var ids = loadIDs()
        if let id = ids.removeValue(forKey: from) { ids[to] = id; saveIDs(ids) }
    }

    public func modified(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url(path).path)[.modificationDate] as? Date) ?? Date()
    }

    public func created(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url(path).path)[.creationDate] as? Date) ?? modified(path)
    }

    /// Every Markdown file in the vault, relative to the root, skipping `.moss` and hidden folders.
    public func markdownFiles() -> [String] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let u as URL in e {
            let ext = u.pathExtension.lowercased()
            guard ["md", "markdown"].contains(ext) else { continue }
            let p = u.standardizedFileURL.path
            if p.hasPrefix(base) { out.append(String(p.dropFirst(base.count))) }
        }
        return out.sorted()
    }

    public func uniquePath(folder: String, base: String, ext: String = "md") -> String {
        var candidate = "\(folder)/\(base).\(ext)"
        var n = 2
        while exists(candidate) { candidate = "\(folder)/\(base)-\(n).\(ext)"; n += 1 }
        return candidate
    }

    // MARK: ids for files Moss did not create (kept beside, never written into your file)

    func loadIDs() -> [String: String] {
        if let c = idsCache { return c }
        let ids = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: idsURL))) ?? [:]
        idsCache = ids
        return ids
    }

    func saveIDs(_ ids: [String: String]) {
        idsCache = ids
        if let data = try? JSONEncoder().encode(ids) { try? data.write(to: idsURL, options: .atomic) }
    }

    func externalID(for path: String) -> String {
        lock.lock(); defer { lock.unlock() }
        var ids = loadIDs()
        if let id = ids[path] { return id }
        let id = "f" + Text.hash(path + "\(Date().timeIntervalSince1970)", length: 9)
        ids[path] = id
        saveIDs(ids)
        return id
    }

    // MARK: notes

    public static func kind(forPath path: String) -> NoteKind {
        switch path.split(separator: "/").first.map(String.init) {
        case "jots": return .jot
        case "meetings": return .meeting
        case "people": return .person
        case "topics": return .topic
        default: return .note
        }
    }

    /// Reads one note. The body returned is exactly the bytes after any front matter.
    public func loadNote(_ path: String) -> (Note, FrontMatter?)? {
        guard let text = read(path) else { return nil }
        let (fm, body) = FrontMatter.split(text)
        let id = fm?.string("id") ?? externalID(for: path)
        let kind = fm?.string("kind").flatMap(NoteKind.init(rawValue:)) ?? Self.kind(forPath: path)
        let fallback = (path as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")
        let title = fm?.string("title") ?? fm?.string("name") ?? (kind == .jot ? Text.title(body: body, fallback: fallback) : Text.title(body: body, fallback: fallback))
        let created = Dates.parse(fm?.string("created")) ?? created(path)
        let author = fm?.string("author").flatMap(Author.init(rawValue:)) ?? .you
        let note = Note(id: id, kind: kind, title: title, path: path, created: created, modified: modified(path), author: author, body: body)
        return (note, fm)
    }

    // MARK: trash (undo for deletes and creations)

    func trash(_ path: String) throws -> String {
        let dest = ".moss/trash/\(Text.newID())/\(path)"
        try move(path, to: dest)
        return dest
    }
}
