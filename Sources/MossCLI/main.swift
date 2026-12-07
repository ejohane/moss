import Foundation
import MossCore

// moss: the same commands as the app, for you and for any agent that can run a shell.
//   moss jot "Priya wants the RFC before Thursday"
//   moss today --json
//   moss meetings import ~/Desktop/outlook-today.png
//   moss promise list --due week --json
//   moss undo a81f
// Every command: moss <noun> <verb> [positional…] [--arg value…] [--json] [--dry-run]

setvbuf(stdout, nil, _IOLBF, 0)

struct CLI {
    var args: [String]
    var json = false
    var dryRun = false
    var garden = true
    var vaultPath: String?
    var actor: Actor?
    var reason: String?
    var date: String?

    static let aliases: [String: String] = [
        "meetings": "meeting", "promises": "promise", "people": "person", "persons": "person", "topics": "topic",
        "notes": "note", "jots": "jot", "links": "link", "logs": "log",
    ]

    static let shortcuts: [String: String] = [
        "jot": "jot.create", "today": "today.show", "log": "log.list", "undo": "undo", "search": "note.search",
        "reindex": "reindex", "status": "ai.status", "garden": "garden.run",
    ]

    static func defaultVault() -> String {
        if let env = ProcessInfo.processInfo.environment["MOSS_VAULT"], !env.isEmpty { return env }
        if let app = UserDefaults(suiteName: "com.erikjohansson.Moss")?.string(forKey: "vaultPath"), !app.isEmpty { return app }
        return NSHomeDirectory() + "/Moss"
    }

    static func callerName() -> String? {
        let ppid = getppid()
        var buf = [CChar](repeating: 0, count: 1024)
        guard proc_name(ppid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    mutating func parseGlobalFlags() {
        var rest: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--json": json = true
            case "--dry-run": dryRun = true
            case "--no-garden": garden = false
            case "--vault": i += 1; vaultPath = i < args.count ? args[i] : nil
            case "--actor": i += 1; actor = i < args.count ? Actor(rawValue: args[i]) : nil
            case "--reason": i += 1; reason = i < args.count ? args[i] : nil
            case "--now": i += 1; date = i < args.count ? args[i] : nil
            default: rest.append(a)
            }
            i += 1
        }
        args = rest
    }

    /// Who is calling: a person at a terminal (cli) or an agent. Agents set MOSS_ACTOR=agent or run without a terminal.
    var resolvedActor: Actor {
        if let actor { return actor == .you ? .cli : actor }
        if let env = ProcessInfo.processInfo.environment["MOSS_ACTOR"], let a = Actor(rawValue: env) { return a == .you ? .cli : a }
        return isatty(STDIN_FILENO) == 1 ? .cli : .agent
    }

    func fail(_ message: String, code: Int32 = 1) -> Never {
        if json {
            print((try? JSON.object(["error": .string(message)]).encodedString()) ?? "{\"error\":\"\(message)\"}")
        } else {
            FileHandle.standardError.write(Data("moss: \(message)\n".utf8))
        }
        exit(code)
    }

    func printHelp(_ moss: Moss?) {
        print("""
        moss: notes that come back to you. Every action is a command, the same one the app runs.

        Usage
          moss jot "text"                      save a jot exactly as typed (@person #topic [] promise)
          moss today [--json]                  what matters right now
          moss meetings import <image>         add meetings from a calendar screenshot
          moss meetings preview <image>        show what a screenshot contains, add nothing
          moss meeting upsert --title T --start 2026-12-07T14:00 [--end …] [--attendees "A, B"]
          moss promise list [--due today|week|someday] [--status open|done|all]
          moss promise done <id>               also: snooze, dismiss, reopen, accept
          moss search <words>
          moss log [--limit 20]                every change, with who and why
          moss undo [<id>]                     reverse any logged action (latest if no id)
          moss commands [--json]               every command with its arguments, for agents
          moss run <command> '<json args>'     call any command directly

        Global flags
          --json  structured output     --dry-run  show the action without applying it
          --vault <folder>  (default \(Self.defaultVault()))   --actor cli|agent   --reason "why"
          --no-garden  skip linking and promise detection after a jot

        Agents: set MOSS_ACTOR=agent. Agent changes are logged with the calling process and can be undone.
        Agents cannot change text a person wrote; use `moss note propose_edit` to suggest an edit.
        """)
    }

    mutating func main() async {
        parseGlobalFlags()
        guard let first = args.first, !["help", "--help", "-h"].contains(first) else { printHelp(nil); return }
        if first == "--version" || first == "version" { print("moss \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")"); return }

        let moss: Moss
        do { moss = try Moss(root: URL(fileURLWithPath: ((vaultPath ?? Self.defaultVault()) as NSString).expandingTildeInPath)) }
        catch { fail("cannot open notes folder: \(error)") }

        if first == "commands" {
            let specs = moss.specs.filter { !$0.hidden }
            if json { print((try? JSON.from(specs).encodedString()) ?? "[]"); return }
            for s in specs {
                let a = s.args.map { $0.required ? "<\($0.name)>" : "[--\($0.name)]" }.joined(separator: " ")
                print("\(s.name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(a)")
                print("    \(s.summary)\(s.actors.count < Actor.allCases.count ? "  (only: \(s.actors.map(\.rawValue).joined(separator: ", ")))" : "")")
            }
            return
        }

        // Resolve the command name and its positional arguments.
        var command: String
        var rest: [String]
        if first == "run" {
            guard args.count >= 2 else { fail("usage: moss run <command> '<json>'") }
            command = args[1]
            let payload = args.count > 2 ? args[2] : "{}"
            guard let a = try? JSON.parse(payload) else { fail("arguments must be a JSON object") }
            await execute(moss, command, a)
            return
        } else if let s = Self.shortcuts[first] {
            command = s; rest = Array(args.dropFirst())
        } else {
            let noun = Self.aliases[first] ?? first
            guard args.count >= 2 else { fail("usage: moss \(first) <verb>. Try `moss commands`.") }
            command = "\(noun).\(args[1])"
            if noun == "meeting", args[1] == "add" { command = "meeting.upsert" }
            rest = Array(args.dropFirst(2))
        }
        guard let spec = moss.spec(command) else { fail("unknown command \(command). Try `moss commands`.") }

        var obj: [String: JSON] = [:]
        var positionals: [String] = []
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2)).replacingOccurrences(of: "-", with: "_")
                let type = spec.args.first { $0.name == key }?.type
                if type == "bool", i + 1 >= rest.count || rest[i + 1].hasPrefix("--") { obj[key] = true; i += 1; continue }
                guard i + 1 < rest.count else { fail("--\(key) needs a value") }
                let v = rest[i + 1]
                obj[key] = type == "array" ? .array(v.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
                    : type == "int" || type == "number" ? (Double(v).map(JSON.number) ?? .string(v))
                    : type == "object" ? ((try? JSON.parse(v)) ?? .string(v)) : .string(v)
                i += 2
            } else { positionals.append(a); i += 1 }
        }
        if ["jot.create", "note.search"].contains(command), !positionals.isEmpty {
            obj[spec.args[0].name] = .string(positionals.joined(separator: " ")); positionals = []
        }
        if command == "meeting.import" || command == "meeting.preview", let p = positionals.first {
            obj["image"] = .string(p); positionals.removeFirst()
        }
        for arg in spec.args where obj[arg.name] == nil {
            guard !positionals.isEmpty else { break }
            obj[arg.name] = .string(positionals.removeFirst())
        }
        if let date, obj["date"] == nil, spec.args.contains(where: { $0.name == "date" }) { obj["date"] = .string(date) }
        await execute(moss, command, .object(obj))
    }

    func execute(_ moss: Moss, _ command: String, _ args: JSON) async {
        let actor = resolvedActor
        let now = date.flatMap(Dates.parse) ?? Date()
        let ctx = CommandContext(actor: actor, reason: reason, process: actor == .agent ? Self.callerName() : nil, dryRun: dryRun, now: now)
        do {
            let outcome = try await moss.run(command, args, ctx)
            var gardenEntries: [ActionEntry] = []
            if garden, !dryRun, command == "jot.create" || command == "note.create", let id = outcome.result.output["id"]?.string {
                // Fast on-device filing now; if an AI provider is on, it tends the jot in the background
                // (a detached `moss garden links`), so capture never waits on a model.
                gardenEntries = await Gardener(moss: moss, provider: nil).tend(noteID: id)
                if AI.provider(for: moss.config) != nil, ProcessInfo.processInfo.environment["MOSS_NO_BACKGROUND"] == nil {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
                    p.arguments = ["--vault", moss.vault.root.path, "--actor", "system", "garden", "links", "--id", id]
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
                    try? p.run()
                }
            }
            if json {
                var out = outcome.result.output
                if case .object(var o) = out {
                    if let e = outcome.entry { o["log_id"] = .string(e.id) }
                    if !gardenEntries.isEmpty { o["gardener"] = (try? JSON.from(gardenEntries.map { ["id": $0.id, "summary": $0.summary, "command": $0.command] })) ?? .null }
                    out = .object(o)
                }
                print((try? out.encodedString()) ?? "null")
            } else {
                if let e = outcome.entry {
                    print("✓ \(outcome.result.message)   (\(actor.rawValue), undo: \(e.id))")
                } else {
                    print(outcome.result.message)
                }
                for g in gardenEntries { print("  → \(g.summary)   (moss, undo: \(g.id))") }
            }
        } catch {
            fail("\(error)")
        }
    }
}

@MainActor func start() async {
    var cli = CLI(args: Array(CommandLine.arguments.dropFirst()))
    await cli.main()
}
await start()
