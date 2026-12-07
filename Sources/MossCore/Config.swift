import Foundation

public enum Profile: String, Codable, Sendable, CaseIterable { case work, home }

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case copilot      // GitHub Copilot through the Copilot CLI (the only one allowed at work)
    case anthropic    // Anthropic API
    case openai       // OpenAI or any OpenAI-compatible server, including Ollama
    case ollama       // local model (OpenAI-compatible endpoint on localhost)
    case off          // no AI; Moss uses its on-device heuristics only

    public var label: String {
        switch self {
        case .copilot: return "GitHub Copilot"
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .ollama: return "Local model (Ollama)"
        case .off: return "Off"
        }
    }
}

/// `.moss/config.toml`: profile, provider per profile, hotkey. A tiny TOML subset (sections and `key = "value"`).
public struct MossConfig: Sendable, Equatable {
    public struct ProfileSettings: Sendable, Equatable {
        public var provider: ProviderKind
        public var model: String
        public var endpoint: String
    }

    public var profile: Profile = .work
    public var work = ProfileSettings(provider: .copilot, model: "", endpoint: "")
    public var home = ProfileSettings(provider: .anthropic, model: "claude-sonnet-5-5", endpoint: "")
    public var hotkey = "option+space"
    public var gardener = true

    public init() {}

    public var active: ProfileSettings {
        get { profile == .work ? work : home }
        set { if profile == .work { work = newValue } else { home = newValue } }
    }

    /// At work only Copilot (or nothing) may run. Enforced here, not in a prompt.
    public var effectiveProvider: ProviderKind {
        let p = active.provider
        if profile == .work, p != .copilot { return .off }
        return p
    }

    public static func load(_ url: URL) -> MossConfig {
        var c = MossConfig()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return c }
        var section = ""
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") { section = String(line.dropFirst().dropLast()); continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let key = parts[0]
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            switch (section, key) {
            case ("", "profile"): c.profile = Profile(rawValue: value) ?? .work
            case ("", "hotkey"): c.hotkey = value
            case ("", "gardener"): c.gardener = value != "false"
            case ("work", "provider"): c.work.provider = ProviderKind(rawValue: value) ?? .copilot
            case ("work", "model"): c.work.model = value
            case ("work", "endpoint"): c.work.endpoint = value
            case ("home", "provider"): c.home.provider = ProviderKind(rawValue: value) ?? .anthropic
            case ("home", "model"): c.home.model = value
            case ("home", "endpoint"): c.home.endpoint = value
            default: break
            }
        }
        return c
    }

    public var rendered: String {
        """
        # Moss settings. Safe to edit by hand.
        profile = "\(profile.rawValue)"
        hotkey = "\(hotkey)"
        gardener = \(gardener)

        [work]
        # Work allows GitHub Copilot only. Any other provider is refused while this profile is on.
        provider = "\(work.provider.rawValue)"
        model = "\(work.model)"
        endpoint = "\(work.endpoint)"

        [home]
        provider = "\(home.provider.rawValue)"
        model = "\(home.model)"
        endpoint = "\(home.endpoint)"

        """
    }

    public func save(_ url: URL) throws { try Data(rendered.utf8).write(to: url, options: .atomic) }
}
