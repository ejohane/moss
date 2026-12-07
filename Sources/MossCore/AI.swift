import Foundation
import Security

/// One interface for every model. The profile decides which one runs; Work allows Copilot only.
public protocol AIProvider: Sendable {
    var kind: ProviderKind { get }
    var label: String { get }
    func complete(system: String, prompt: String) async throws -> String
}

public struct AIError: Error, LocalizedError, CustomStringConvertible {
    public var description: String
    public init(_ d: String) { description = d }
    public var errorDescription: String? { description }
}

public enum AI {
    /// The provider for the current profile, or nil when AI is off (Moss then uses on-device heuristics only).
    public static func provider(for config: MossConfig, environment: [String: String] = ProcessInfo.processInfo.environment) -> (any AIProvider)? {
        let s = config.active
        switch config.effectiveProvider {
        case .off: return nil
        case .copilot: return CopilotCLIProvider(model: s.model.isEmpty ? nil : s.model)
        case .anthropic:
            guard let key = environment["ANTHROPIC_API_KEY"] ?? Keychain.read("anthropic") else { return nil }
            return AnthropicProvider(apiKey: key, model: s.model.isEmpty ? "claude-sonnet-5-5" : s.model, endpoint: s.endpoint)
        case .openai:
            guard let key = environment["OPENAI_API_KEY"] ?? Keychain.read("openai") else { return nil }
            return OpenAICompatibleProvider(kind: .openai, apiKey: key, model: s.model.isEmpty ? "gpt-5" : s.model,
                                            endpoint: s.endpoint.isEmpty ? "https://api.openai.com/v1" : s.endpoint)
        case .ollama:
            return OpenAICompatibleProvider(kind: .ollama, apiKey: nil, model: s.model.isEmpty ? "llama3.2" : s.model,
                                            endpoint: s.endpoint.isEmpty ? "http://localhost:11434/v1" : s.endpoint)
        }
    }

    /// Pulls the first JSON object or array out of a model reply (models like to add prose or code fences).
    public static func extractJSON(_ text: String) -> JSON? {
        let cleaned = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        if let j = try? JSON.parse(cleaned.trimmingCharacters(in: .whitespacesAndNewlines)) { return j }
        let chars = Array(cleaned)
        for (open, close) in [("{", "}"), ("[", "]")] {
            guard let start = chars.firstIndex(of: Character(open)) else { continue }
            var depth = 0, inString = false, escaped = false
            for i in start..<chars.count {
                let c = chars[i]
                if inString { if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }; continue }
                if c == "\"" { inString = true }
                else if c == Character(open) { depth += 1 }
                else if c == Character(close) { depth -= 1; if depth == 0 { return try? JSON.parse(String(chars[start...i])) } }
            }
        }
        return nil
    }
}

// MARK: - Copilot (work)

/// GitHub Copilot through the Copilot CLI, which signs in with your GitHub account. No tools, no file access.
public struct CopilotCLIProvider: AIProvider {
    public let kind = ProviderKind.copilot
    public var label: String { "GitHub Copilot" + (model.map { " · \($0)" } ?? "") }
    public var model: String?
    public var executable: String?

    public init(model: String? = nil, executable: String? = nil) { self.model = model; self.executable = executable }

    public static func locate() -> String? {
        let candidates = ["/opt/homebrew/bin/copilot", "/usr/local/bin/copilot", NSHomeDirectory() + "/.local/bin/copilot", NSHomeDirectory() + "/.npm-global/bin/copilot"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let p = "\(dir)/copilot"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public func complete(system: String, prompt: String) async throws -> String {
        guard let exe = executable ?? Self.locate() else { throw AIError("The GitHub Copilot CLI is not installed. Install it with `brew install copilot-cli`, then run `copilot` once to sign in.") }
        let full = "\(system)\n\n\(prompt)"
        var args = ["-p", full, "-s", "--no-custom-instructions", "--stream", "off", "--deny-tool=shell", "--deny-tool=write"]
        if let model { args += ["--model", model] }
        let out = try await Shell.run(exe, args, cwd: FileManager.default.temporaryDirectory, timeout: 240)
        guard out.status == 0 else { throw AIError("Copilot failed: \(out.stderr.isEmpty ? out.stdout : out.stderr)".prefix(400).description) }
        return out.stdout.split(separator: "\n").map { line -> String in
            var l = String(line)
            if l.hasPrefix("● ") { l.removeFirst(2) }
            return l
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Anthropic (home)

public struct AnthropicProvider: AIProvider {
    public let kind = ProviderKind.anthropic
    public var label: String { "Anthropic · \(model)" }
    let apiKey: String
    let model: String
    let endpoint: String

    public init(apiKey: String, model: String, endpoint: String = "") { self.apiKey = apiKey; self.model = model; self.endpoint = endpoint }

    public func complete(system: String, prompt: String) async throws -> String {
        var req = URLRequest(url: URL(string: endpoint.isEmpty ? "https://api.anthropic.com/v1/messages" : endpoint)!)
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: JSON = ["model": .string(model), "max_tokens": 2000, "system": .string(system),
                          "messages": [["role": "user", "content": .string(prompt)]]]
        req.httpBody = Data(try body.encodedString(pretty: false).utf8)
        req.timeoutInterval = 120
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = try JSONDecoder().decode(JSON.self, from: data)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw AIError("Anthropic: \(json["error"]?["message"]?.string ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")") }
        return (json["content"]?.array ?? []).compactMap { $0["text"]?.string }.joined()
    }
}

// MARK: - OpenAI-compatible (OpenAI, Ollama, LM Studio…)

public struct OpenAICompatibleProvider: AIProvider {
    public let kind: ProviderKind
    public var label: String { "\(kind.label) · \(model)" }
    let apiKey: String?
    let model: String
    let endpoint: String

    public init(kind: ProviderKind, apiKey: String?, model: String, endpoint: String) { self.kind = kind; self.apiKey = apiKey; self.model = model; self.endpoint = endpoint }

    public func complete(system: String, prompt: String) async throws -> String {
        var req = URLRequest(url: URL(string: endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions")!)
        req.httpMethod = "POST"
        if let apiKey { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: JSON = ["model": .string(model), "messages": [["role": "system", "content": .string(system)], ["role": "user", "content": .string(prompt)]]]
        req.httpBody = Data(try body.encodedString(pretty: false).utf8)
        req.timeoutInterval = 120
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = try JSONDecoder().decode(JSON.self, from: data)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw AIError("\(kind.label): \(json["error"]?["message"]?.string ?? "HTTP error")") }
        return json["choices"]?.array?.first?["message"]?["content"]?.string ?? ""
    }
}

// MARK: - Test double

/// A scripted provider for tests and demos: returns canned replies in order, and records prompts.
public final class ScriptedProvider: AIProvider, @unchecked Sendable {
    public let kind = ProviderKind.off
    public let label = "Scripted"
    private var replies: [String]
    public private(set) var prompts: [String] = []
    private let lock = NSLock()
    public init(_ replies: [String]) { self.replies = replies }
    public func complete(system: String, prompt: String) async throws -> String {
        lock.withLock {
            prompts.append(prompt)
            return replies.isEmpty ? "{}" : replies.removeFirst()
        }
    }
}

// MARK: - Process helper

public enum Shell {
    public struct Output: Sendable { public var status: Int32; public var stdout: String; public var stderr: String }

    public static func run(_ exe: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 60) async throws -> Output {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let cwd { p.currentDirectoryURL = cwd }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            env["NO_COLOR"] = "1"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            p.standardInput = FileHandle.nullDevice
            let outBuf = LockedData(), errBuf = LockedData()
            out.fileHandleForReading.readabilityHandler = { outBuf.append($0.availableData) }
            err.fileHandleForReading.readabilityHandler = { errBuf.append($0.availableData) }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                outBuf.append(out.fileHandleForReading.readDataToEndOfFile())
                errBuf.append(err.fileHandleForReading.readDataToEndOfFile())
                cont.resume(returning: Output(status: proc.terminationStatus, stdout: outBuf.string, stderr: errBuf.string))
            }
            do { try p.run() } catch { cont.resume(throwing: error); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
}

final class LockedData: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

// MARK: - Keychain (API keys never go in config.toml)

public enum Keychain {
    static let service = "com.erikjohansson.Moss"

    public static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func write(_ account: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
