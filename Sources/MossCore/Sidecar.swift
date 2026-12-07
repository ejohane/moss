import Foundation

/// AI output and state that lives beside a note, never inside it: `.moss/sidecar/<note-id>.json`.
public struct Sidecar: Codable, Sendable, Equatable {
    public struct AINote: Codable, Sendable, Equatable {
        public var text: String
        public var by: String
        public var at: Date
        public init(text: String, by: String, at: Date = Date()) { self.text = text; self.by = by; self.at = at }
    }

    public struct SuggestedLink: Codable, Sendable, Equatable {
        public var to: String           // entity id
        public var origin: LinkOrigin
        public var confidence: Double
        public var status: LinkStatus
        public var reason: String?
    }

    public struct Overlay: Codable, Sendable, Equatable {
        public var status: PromiseStatus
        public var snoozedUntil: Date?
        public var completed: Date?
        public var bucket: DueBucket?
    }

    public struct Proposal: Codable, Sendable, Equatable {
        public var id: String
        public var body: String
        public var reason: String
        public var by: String
        public var at: Date
    }

    public var summary: AINote?
    public var prep: AINote?
    public var links: [SuggestedLink] = []
    public var promises: [Promise] = []            // promises Moss suggested from this note
    public var overlays: [String: Overlay] = [:]    // status of promises you wrote, keyed by promise id
    public var proposals: [Proposal] = []           // edits an agent proposed; applied only when you accept
    public var tidiedTo: String?

    public init() {}

    public var isEmpty: Bool { self == Sidecar() }
}

/// Vault-wide AI state: resurfacing, preferences learned from "Not like this".
public struct GardenState: Codable, Sendable, Equatable {
    public struct Resurfaced: Codable, Sendable, Equatable {
        public var noteID: String
        public var quote: String
        public var reason: String
        public var day: String
        public var by: String
    }
    public var resurfaced: Resurfaced?
    public var preferences: [String] = []
    public var lastTidy: Date?
    public var tidyNote: String?
    public init() {}
}

extension Vault {
    func sidecarURL(_ id: String) -> URL { mossDir.appendingPathComponent("sidecar/\(id).json") }

    public func sidecar(_ id: String) -> Sidecar {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: sidecarURL(id)) else { return Sidecar() }
        return (try? dec.decode(Sidecar.self, from: data)) ?? Sidecar()
    }

    public func saveSidecar(_ id: String, _ s: Sidecar) throws {
        if s.isEmpty { try? FileManager.default.removeItem(at: sidecarURL(id)); return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(s).write(to: sidecarURL(id), options: .atomic)
    }

    func sidecarIDs() -> [String] {
        let dir = mossDir.appendingPathComponent("sidecar")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix("_") }
            .map { String($0.dropLast(5)) }
    }

    var gardenURL: URL { mossDir.appendingPathComponent("sidecar/_garden.json") }

    public func garden() -> GardenState {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: gardenURL) else { return GardenState() }
        return (try? dec.decode(GardenState.self, from: data)) ?? GardenState()
    }

    public func saveGarden(_ g: GardenState) throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(g).write(to: gardenURL, options: .atomic)
    }
}
