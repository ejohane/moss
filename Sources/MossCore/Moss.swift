import Foundation

public struct CommandSpec: Sendable, Codable, Hashable {
    public struct Arg: Sendable, Codable, Hashable {
        public var name: String
        public var type: String
        public var required: Bool
        public var help: String
    }
    public var name: String
    public var summary: String
    public var args: [Arg]
    public var actors: [Actor]
    public var mutates: Bool
    public var hidden: Bool = false
}

public struct CommandResult: Sendable {
    public var output: JSON
    public var message: String
    public var inverse: Invocation?
    public var changed: [String] = []   // vault-relative paths
    public init(output: JSON = .null, message: String, inverse: Invocation? = nil, changed: [String] = []) {
        self.output = output; self.message = message; self.inverse = inverse; self.changed = changed
    }
}

public struct CommandContext: Sendable {
    public var actor: Actor
    public var reason: String?
    public var process: String?
    public var dryRun: Bool
    public var now: Date
    public init(actor: Actor, reason: String? = nil, process: String? = nil, dryRun: Bool = false, now: Date = Date()) {
        self.actor = actor; self.reason = reason; self.process = process; self.dryRun = dryRun; self.now = now
    }
}

public struct MossError: Error, CustomStringConvertible, LocalizedError {
    public var description: String
    public init(_ d: String) { description = d }
    public var errorDescription: String? { description }
    static func notFound(_ what: String) -> MossError { MossError("Not found: \(what)") }
    static func forbidden(_ cmd: String, _ actor: Actor) -> MossError {
        MossError("\(actor.rawValue) may not run \(cmd). Your words are the stone: only you can change text you wrote.")
    }
}

public struct RunOutcome: Sendable {
    public var result: CommandResult
    public var entry: ActionEntry?
}

typealias Handler = @Sendable (Moss, JSON, CommandContext) async throws -> CommandResult

/// The shared core. The app, the CLI and AI all act through `run`, so every change is checked and logged the same way.
public final class Moss: @unchecked Sendable {
    public let vault: Vault
    public let index: Index
    public let log: ActionLog
    var handlers: [String: (CommandSpec, Handler)] = [:]
    private let observersLock = NSLock()
    private var observers: [UUID: @Sendable ([String]) -> Void] = [:]

    public init(root: URL) throws {
        vault = try Vault(root: root)
        index = try Index(vault: vault)
        log = ActionLog(dir: vault.mossDir.appendingPathComponent("log"))
        registerAll()
        if index.count() == 0, !vault.markdownFiles().isEmpty { try index.reindex() }
        if !FileManager.default.fileExists(atPath: vault.configURL.path) { try? MossConfig().save(vault.configURL) }
    }

    public var config: MossConfig {
        get { MossConfig.load(vault.configURL) }
    }

    public func saveConfig(_ c: MossConfig) throws { try c.save(vault.configURL); notify([".moss/config.toml"]) }

    // MARK: observers

    @discardableResult
    public func observe(_ f: @escaping @Sendable ([String]) -> Void) -> UUID {
        let id = UUID()
        observersLock.lock(); observers[id] = f; observersLock.unlock()
        return id
    }

    public func notify(_ paths: [String]) {
        observersLock.lock(); let obs = Array(observers.values); observersLock.unlock()
        for o in obs { o(paths) }
    }

    // MARK: commands

    public var specs: [CommandSpec] { handlers.values.map(\.0).sorted { $0.name < $1.name } }

    func register(_ name: String, _ summary: String, args: [(String, String, Bool, String)] = [], actors: [Actor] = Actor.allCases,
                  mutates: Bool = true, hidden: Bool = false, _ handler: @escaping Handler) {
        let spec = CommandSpec(name: name, summary: summary, args: args.map { .init(name: $0.0, type: $0.1, required: $0.2, help: $0.3) },
                               actors: actors, mutates: mutates, hidden: hidden)
        handlers[name] = (spec, handler)
    }

    public func spec(_ name: String) -> CommandSpec? { handlers[name]?.0 }

    @discardableResult
    public func run(_ command: String, _ args: JSON = [:], _ ctx: CommandContext) async throws -> RunOutcome {
        try await run(Invocation(command, args), ctx)
    }

    @discardableResult
    public func run(_ inv: Invocation, _ ctx: CommandContext) async throws -> RunOutcome {
        guard let (spec, handler) = handlers[inv.command] else { throw MossError("Unknown command \(inv.command). Try `moss commands`.") }
        guard spec.actors.contains(ctx.actor) else { throw MossError.forbidden(inv.command, ctx.actor) }
        for a in spec.args where a.required {
            if inv.args[a.name] == nil || inv.args[a.name] == .null { throw MossError("\(inv.command) needs \(a.name): \(a.help)") }
        }
        if ctx.dryRun && spec.mutates {
            return RunOutcome(result: CommandResult(output: ["command": .string(inv.command), "args": inv.args, "actor": .string(ctx.actor.rawValue), "applied": false],
                                                    message: "dry run: \(inv.command) would run as \(ctx.actor.rawValue); nothing changed"), entry: nil)
        }
        let result = try await handler(self, inv.args, ctx)
        var entry: ActionEntry?
        if spec.mutates {
            let e = ActionEntry(id: log.newID(), time: ctx.now, actor: ctx.actor, process: ctx.process, command: inv.command, args: inv.args,
                                inverse: result.inverse, reason: ctx.reason, summary: result.message, undoes: nil)
            try log.append(e)
            entry = e
        }
        if !result.changed.isEmpty || spec.mutates { notify(result.changed) }
        return RunOutcome(result: result, entry: entry)
    }

    /// Reverses one logged action by running its inverse. Undo of an undo is not offered; run the command again instead.
    public func undo(_ id: String?, actor: Actor, onlyAI: Bool = false) async throws -> ActionEntry {
        let entries = log.entries(limit: 2000)
        let target: ActionEntry?
        if let id {
            target = entries.first { $0.id == id || $0.id.hasPrefix(id) }
        } else {
            target = entries.first { !$0.undone && $0.undoes == nil && $0.inverse != nil && (!onlyAI || $0.actor.isAI) }
        }
        guard let t = target else { throw MossError.notFound(id.map { "log entry \($0)" } ?? "anything to undo") }
        guard !t.undone else { throw MossError("\(t.id) is already undone.") }
        guard let inverse = t.inverse, let (_, handler) = handlers[inverse.command] else { throw MossError("\(t.id) (\(t.command)) cannot be undone.") }
        let ctx = CommandContext(actor: actor, reason: "undo \(t.id)")
        let result = try await handler(self, inverse.args, ctx)
        let e = ActionEntry(id: log.newID(), time: Date(), actor: actor, process: nil, command: "undo", args: ["id": .string(t.id)], inverse: nil,
                            reason: nil, summary: "undid \(t.id): \(t.summary)", undoes: t.id)
        try log.append(e)
        notify(result.changed)
        return e
    }

    // MARK: helpers used by handlers

    func write(_ path: String, _ text: String) throws {
        try vault.write(path, text)
        try index.update(path: path)
    }

    func resolveNote(_ ref: JSON?) throws -> Note {
        guard let s = ref?.string, !s.isEmpty else { throw MossError("A note id or path is required.") }
        if let n = index.note(id: s) ?? index.note(path: s) { return n }
        if let n = index.notes(limit: 100_000).first(where: { $0.id.hasPrefix(s) || $0.path.hasSuffix(s) }) { return n }
        throw MossError.notFound("note \(s)")
    }

    func resolveEntity(_ ref: JSON?, kind: NoteKind?) throws -> Entity {
        guard let s = ref?.string, !s.isEmpty else { throw MossError("A person or topic is required.") }
        if let e = index.entity(id: s) { return e }
        let key = s.hasPrefix("@") || s.hasPrefix("#") ? String(s.dropFirst()) : s
        if let e = index.entity(alias: key, kind: kind) { return e }
        throw MossError.notFound("\(kind?.rawValue ?? "entity") \(s)")
    }

    func author(for actor: Actor) -> Author {
        switch actor {
        case .you, .cli: return .you
        case .agent: return .agent
        case .moss, .system: return .moss
        }
    }

    /// Rewrites only the front matter Moss owns; the body bytes are carried over untouched.
    func rewriteFrontMatter(_ path: String, _ change: (inout FrontMatter) -> Void) throws {
        guard let text = vault.read(path) else { throw MossError.notFound(path) }
        let (fmOpt, body) = FrontMatter.split(text)
        guard var fm = fmOpt else { throw MossError("\(path) has no Moss front matter; Moss will not add any to a file you wrote.") }
        change(&fm)
        try write(path, fm.rendered + body)
    }
}

public enum Promises {
    public static func id(noteID: String, text: String) -> String {
        "p" + Text.hash(noteID + "|" + text.trimmingCharacters(in: .whitespaces).lowercased(), length: 7)
    }
}
