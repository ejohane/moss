import Foundation

/// The light jot syntax: `@person`, `#topic`, `[]` promise, `!` important, and Markdown task boxes.
public enum Syntax {
    public struct PromiseLine: Sendable, Equatable {
        public var line: Int          // 0-based line index in the body
        public var text: String       // the promise, without the marker
        public var done: Bool
        public var isTaskBox: Bool
    }

    public static func mentions(_ body: String) -> [String] { tokens(body, prefix: "@") }
    public static func topics(_ body: String) -> [String] { tokens(body, prefix: "#") }

    static func tokens(_ body: String, prefix: Character) -> [String] {
        var found: [String] = []
        var inCode = false
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            let chars = Array(line)
            var i = 0
            while i < chars.count {
                if chars[i] == prefix, i + 1 < chars.count, chars[i + 1].isLetter,
                   i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "/" || chars[i - 1] == "&") {
                    var j = i + 1
                    while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "-" || chars[j] == "_" || chars[j] == "." { j += 1 }
                    var token = String(chars[(i + 1)..<j])
                    while token.hasSuffix(".") || token.hasSuffix("-") { token.removeLast() }
                    if !token.isEmpty, !found.contains(token.lowercased()) { found.append(token.lowercased()) }
                    i = j
                } else { i += 1 }
            }
        }
        return found
    }

    public static func isImportant(_ body: String) -> Bool {
        let t = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("!") || t.hasSuffix(" !")
    }

    /// Lines that are promises you wrote: a leading `[]`/`[ ]`/`[x]`, or a Markdown task box.
    public static func promiseLines(_ body: String) -> [PromiseLine] {
        var out: [PromiseLine] = []
        var inCode = false
        for (i, raw) in body.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            for marker in ["[] ", "[ ] ", "[x] ", "[X] "] where t.hasPrefix(marker) {
                out.append(PromiseLine(line: i, text: String(t.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces),
                                       done: marker.lowercased().contains("x"), isTaskBox: false))
            }
            for marker in ["- [ ] ", "* [ ] ", "- [x] ", "* [x] ", "- [X] ", "* [X] "] where t.hasPrefix(marker) {
                out.append(PromiseLine(line: i, text: String(t.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces),
                                       done: marker.lowercased().contains("x"), isTaskBox: true))
            }
        }
        return out
    }

    /// Toggles only the checkbox character on one task-box line. Nothing else in the text changes.
    public static func settingTaskBox(_ body: String, line: Int, done: Bool) -> String? {
        var lines = body.components(separatedBy: "\n")
        guard line >= 0, line < lines.count else { return nil }
        let l = lines[line]
        guard let r = l.range(of: done ? "[ ]" : "[x]") ?? (done ? nil : l.range(of: "[X]")) else { return nil }
        lines[line] = l.replacingCharacters(in: r, with: done ? "[x]" : "[ ]")
        return lines.joined(separator: "\n")
    }

    /// Who owns a promise and who it is with, from the words alone.
    public static func owner(of text: String) -> (PromiseOwner, String?) {
        let lower = text.lowercased()
        let mentions = self.mentions(text)
        let themPatterns = ["will send me", "owes me", "to send me", "promised to", "said they'd", "said she'd", "said he'd", "will get back to me"]
        if let m = mentions.first, themPatterns.contains(where: lower.contains) || lower.hasPrefix("@\(m) will") {
            return (.them, m)
        }
        return (.me, mentions.first)
    }

    /// Due date and bucket from words like today, tomorrow, Friday, this week, by Dec 12.
    public static func due(in text: String, now: Date, calendar: Calendar = .current) -> (Date?, DueBucket) {
        let lower = " " + text.lowercased() + " "
        let today = calendar.startOfDay(for: now)
        func bucket(for date: Date) -> DueBucket {
            if calendar.isDate(date, inSameDayAs: now) || date < today { return .today }
            let endOfWeek = calendar.date(byAdding: .day, value: 7, to: today)!
            return date < endOfWeek ? .week : .someday
        }
        if lower.contains(" today") || lower.contains(" eod") || lower.contains(" tonight") || lower.contains(" asap") { return (today, .today) }
        if lower.contains(" tomorrow") {
            let d = calendar.date(byAdding: .day, value: 1, to: today)!
            return (d, .week)
        }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        for (i, name) in weekdays.enumerated() {
            let short = String(name.prefix(3))
            if lower.contains(" \(name)") || lower.contains(" by \(short) ") || lower.contains(" \(short) ") || lower.contains(" \(name)'s") {
                let target = i + 1
                let current = calendar.component(.weekday, from: today)
                var delta = (target - current + 7) % 7
                if delta == 0 { delta = lower.contains("next \(name)") ? 7 : 0 }
                let d = calendar.date(byAdding: .day, value: delta, to: today)!
                return (d, bucket(for: d))
            }
        }
        if lower.contains("this week") || lower.contains("end of week") || lower.contains(" eow") {
            return (nil, .week)
        }
        if lower.contains("next week") {
            return (calendar.date(byAdding: .day, value: 7, to: today), .someday)
        }
        // "Dec 12" or "12/12"
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["MMM d", "MMMM d", "M/d"] {
            f.dateFormat = fmt
            for word in text.components(separatedBy: CharacterSet(charactersIn: ",;()")) {
                let w = word.replacingOccurrences(of: "by ", with: "").trimmingCharacters(in: .whitespaces)
                let parts = w.split(separator: " ")
                for n in [2, 1] where parts.count >= n {
                    for start in 0...(parts.count - n) {
                        let candidate = parts[start..<(start + n)].joined(separator: " ")
                        if let parsed = f.date(from: candidate) {
                            var comps = calendar.dateComponents([.month, .day], from: parsed)
                            comps.year = calendar.component(.year, from: now)
                            if var d = calendar.date(from: comps) {
                                if d < calendar.date(byAdding: .day, value: -30, to: today)! { d = calendar.date(byAdding: .year, value: 1, to: d)! }
                                return (d, bucket(for: d))
                            }
                        }
                    }
                }
            }
        }
        return (nil, .someday)
    }

    /// Heuristic promise detection for sentences you did not mark (used when AI is off, and as a hint to AI).
    public static func looksLikePromise(_ sentence: String) -> Bool {
        let l = sentence.lowercased()
        let cues = ["i'll ", "i will ", "i need to ", "i should ", "i owe ", "follow up", "send ", "get back to", "remind me", "todo", "to do:", "promised", "will send me", "owes me", "ask ", "book ", "review "]
        return cues.contains { l.hasPrefix($0) || l.contains(" " + $0) }
    }
}
