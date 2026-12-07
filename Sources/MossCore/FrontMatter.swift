import Foundation

/// A minimal, order-preserving front matter block (a strict subset of YAML: `key: value` and `key: [a, b]`).
/// The body that follows is always preserved byte for byte.
public struct FrontMatter: Sendable, Equatable {
    public var fields: [(key: String, value: String)] = []

    public init(_ fields: [(String, String)] = []) {
        self.fields = fields.map { (key: $0.0, value: $0.1) }
    }

    public static func == (a: FrontMatter, b: FrontMatter) -> Bool {
        a.fields.map(\.key) == b.fields.map(\.key) && a.fields.map(\.value) == b.fields.map(\.value)
    }

    public subscript(key: String) -> String? {
        get { fields.first { $0.key == key }?.value }
        set {
            if let i = fields.firstIndex(where: { $0.key == key }) {
                if let v = newValue { fields[i].value = v } else { fields.remove(at: i) }
            } else if let v = newValue {
                fields.append((key: key, value: v))
            }
        }
    }

    public func list(_ key: String) -> [String] {
        guard let raw = self[key]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return [] }
        var inner = raw
        if inner.hasPrefix("["), inner.hasSuffix("]") { inner = String(inner.dropFirst().dropLast()) }
        return inner.split(separator: ",").map { Self.unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    public mutating func setList(_ key: String, _ values: [String]) {
        self[key] = values.isEmpty ? nil : "[" + values.map(Self.quoteIfNeeded).joined(separator: ", ") + "]"
    }

    public func string(_ key: String) -> String? { self[key].map { Self.unquote($0.trimmingCharacters(in: .whitespaces)) } }
    public mutating func setString(_ key: String, _ value: String?) { self[key] = value.map(Self.quoteIfNeeded) }

    static func unquote(_ s: String) -> String {
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            let inner = String(s.dropFirst().dropLast())
            return s.hasPrefix("\"") ? inner.replacingOccurrences(of: "\\\"", with: "\"") : inner
        }
        return s
    }

    static func quoteIfNeeded(_ s: String) -> String {
        let special = CharacterSet(charactersIn: ":#[]{},&*!|>'\"%@`")
        if s.isEmpty || s.rangeOfCharacter(from: special) != nil || s != s.trimmingCharacters(in: .whitespaces) {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return s
    }

    public var rendered: String {
        "---\n" + fields.map { "\($0.key): \($0.value)" }.joined(separator: "\n") + "\n---\n"
    }

    /// Splits a document into front matter (if any) and the exact body text that follows it.
    public static func split(_ text: String) -> (FrontMatter?, String) {
        guard text.hasPrefix("---\n") else { return (nil, text) }
        var fm = FrontMatter()
        var cursor = text.index(text.startIndex, offsetBy: 4)
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(of: "\n") ?? text.endIndex
            let trimmed = String(text[cursor..<lineEnd])
            let next = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
            cursor = next
            if trimmed == "---" {
                return (fm, String(text[next...]))
            }
            guard let colon = trimmed.firstIndex(of: ":") else {
                if trimmed.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                return (nil, text) // not front matter we understand; treat whole file as body
            }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            fm.fields.append((key: key, value: value))
        }
        return (nil, text)
    }
}
