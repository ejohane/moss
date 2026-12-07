import Foundation
import Vision
import CoreGraphics
import ImageIO

/// Screenshot import: on-device text recognition, then AI (or a heuristic parser) turns it into meetings.
public enum MeetingImport {
    public struct Draft: Codable, Sendable, Hashable {
        public var title: String
        public var start: Date
        public var end: Date
        public var attendees: [String]
        public init(title: String, start: Date, end: Date, attendees: [String]) { self.title = title; self.start = start; self.end = end; self.attendees = attendees }
    }

    public struct OCRLine: Sendable, Hashable { public var text: String; public var x: Double; public var y: Double; public var height: Double }

    /// Reads text from an image (PNG, JPEG, HEIC) on this Mac. Nothing leaves the machine.
    public static func recognize(imageData: Data) throws -> [OCRLine] {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw AIError("That file is not an image Moss can read.")
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { obs -> OCRLine? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let b = obs.boundingBox
            return OCRLine(text: top.string, x: b.minX, y: 1 - b.maxY, height: b.height)
        }
        return lines.sorted { abs($0.y - $1.y) < 0.004 ? $0.x < $1.x : $0.y < $1.y }
    }

    /// Does this look like a calendar day? (Used to offer "Import N meetings?" when you paste an image.)
    public static func looksLikeCalendar(_ lines: [OCRLine]) -> Bool {
        lines.filter { timeRange(in: $0.text, day: Date()) != nil }.count >= 2
    }

    // MARK: heuristic parser (no AI needed)

    static let timeRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?\s*(?:-|–|—|to)\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?"#,
        options: [.caseInsensitive])

    static func timeRange(in text: String, day: Date) -> (Date, Date, NSRange)? {
        let ns = text as NSString
        guard let m = timeRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? { let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r).lowercased() }
        guard var h1 = Int(group(1) ?? ""), var h2 = Int(group(4) ?? "") else { return nil }
        let m1 = Int(group(2) ?? "0") ?? 0, m2 = Int(group(5) ?? "0") ?? 0
        let ap1 = group(3)?.replacingOccurrences(of: ".", with: ""), ap2 = group(6)?.replacingOccurrences(of: ".", with: "")
        // Must look like a time: either a colon or an am/pm marker
        guard group(2) != nil || group(5) != nil || ap1 != nil || ap2 != nil, h1 <= 23, h2 <= 23 else { return nil }
        func to24(_ h: Int, _ ap: String?) -> Int {
            guard let ap else { return h }
            if ap == "pm", h < 12 { return h + 12 }
            if ap == "am", h == 12 { return 0 }
            return h
        }
        let endAP = ap2 ?? ap1
        h2 = to24(h2, endAP)
        if let ap1 { h1 = to24(h1, ap1) }
        else if let endAP { // "9:30 - 10:00 AM" or "11:30 - 1:00 PM"
            let candidate = to24(h1, endAP)
            h1 = candidate > h2 ? to24(h1, endAP == "pm" ? "am" : "pm") : candidate
        } else if h1 < 7 { h1 += 12; if h2 < 12 { h2 += 12 } } // 24h-less "1:00 - 2:00" afternoon guess
        if ap1 == nil, ap2 == nil, h2 < h1 { h2 += 12 }
        let cal = Calendar.current
        let d0 = cal.startOfDay(for: day)
        guard let s = cal.date(bySettingHour: h1, minute: m1, second: 0, of: d0), var e = cal.date(bySettingHour: min(h2, 23), minute: m2, second: 0, of: d0) else { return nil }
        if e <= s { e = s.addingTimeInterval(1800) }
        return (s, e, m.range)
    }

    static func looksLikeName(_ s: String) -> Bool {
        let words = s.split(separator: " ")
        guard (2...3).contains(words.count), !s.contains(":") else { return false }
        let stop = ["meeting", "teams", "zoom", "room", "review", "sync", "standup", "call", "microsoft", "join", "online"]
        return words.allSatisfy { w in w.first?.isUppercase == true && w.dropFirst().allSatisfy { $0.isLetter || $0 == "." || $0 == "-" || $0 == "'" } }
            && !stop.contains { s.lowercased().contains($0) }
    }

    /// Groups OCR lines into meetings: each time range anchors one meeting; the nearest text above or beside it is the title.
    public static func parse(_ lines: [OCRLine], day: Date) -> [Draft] {
        var drafts: [Draft] = []
        for (i, line) in lines.enumerated() {
            guard let (start, end, range) = timeRange(in: line.text, day: day) else { continue }
            let rest = ((line.text as NSString).replacingCharacters(in: range, with: "")).trimmingCharacters(in: CharacterSet(charactersIn: " ,·|-–—\t"))
            var title = rest
            if title.count < 3 {
                // nearest line above in the same column
                let above = lines[..<i].reversed().first { abs($0.x - line.x) < 0.08 && line.y - $0.y < 0.06 && timeRange(in: $0.text, day: day) == nil }
                title = above?.text ?? "Meeting"
            }
            // attendees: name-like lines just below in the same column
            var attendees: [String] = []
            for next in lines[(i + 1)...] where abs(next.x - line.x) < 0.08 && next.y - line.y < 0.08 {
                if timeRange(in: next.text, day: day) != nil { break }
                for part in next.text.components(separatedBy: CharacterSet(charactersIn: ";,")) {
                    let p = part.trimmingCharacters(in: .whitespaces)
                    if looksLikeName(p) { attendees.append(p) }
                }
            }
            if !drafts.contains(where: { $0.start == start && $0.title == title }) {
                drafts.append(Draft(title: title, start: start, end: end, attendees: attendees))
            }
        }
        return drafts.sorted { $0.start < $1.start }
    }

    // MARK: AI parser

    static func prompt(lines: [OCRLine], day: Date) -> (String, String) {
        let system = """
        You read text recognized from a screenshot of a calendar day view (Outlook, Teams or Google Calendar) and return the meetings in it.
        Reply with JSON only: {"meetings":[{"title":"...","start":"HH:mm","end":"HH:mm","attendees":["Full Name"]}]}.
        Use 24-hour times. Ignore all-day banners, the clock, navigation, and anything that is not a meeting. Never invent meetings.
        """
        let text = lines.map { String(format: "[x %.2f y %.2f] ", $0.x, $0.y) + $0.text }.joined(separator: "\n")
        return (system, "Day: \(Dates.day(day))\nRecognized text, top to bottom:\n\(text)")
    }

    public static func drafts(fromImage data: Data, day: Date, provider: (any AIProvider)?) async throws -> (drafts: [Draft], via: String) {
        let lines = try recognize(imageData: data)
        if let provider {
            do {
                let (system, p) = prompt(lines: lines, day: day)
                let reply = try await provider.complete(system: system, prompt: p)
                if let json = AI.extractJSON(reply), let list = (json["meetings"] ?? json).array {
                    let cal = Calendar.current
                    let d0 = cal.startOfDay(for: day)
                    func at(_ s: String?) -> Date? {
                        guard let s, let d = Dates.parse("\(Dates.day(day))T\(s.count == 4 ? "0" + s : s)") ?? Dates.parse(s) else { return nil }
                        return d < d0 ? nil : d
                    }
                    let drafts = list.compactMap { j -> Draft? in
                        guard let t = j["title"]?.string, let s = at(j["start"]?.string) else { return nil }
                        return Draft(title: t, start: s, end: at(j["end"]?.string) ?? s.addingTimeInterval(1800), attendees: j["attendees"]?.stringArray ?? [])
                    }
                    if !drafts.isEmpty { return (drafts.sorted { $0.start < $1.start }, provider.label) }
                }
            } catch {
                // fall through to the on-device parser
            }
        }
        return (parse(lines, day: day), "on-device")
    }

    /// Adds the drafts through meeting.upsert, so re-importing the same screenshot never duplicates.
    public static func commit(_ drafts: [Draft], moss: Moss, actor: Actor, reason: String?) async throws -> [RunOutcome] {
        var out: [RunOutcome] = []
        for d in drafts {
            let ext = Text.hash("\(d.title.lowercased())|\(Dates.format(d.start))", length: 10)
            out.append(try await moss.run("meeting.upsert", ["title": .string(d.title), "start": .string(Dates.format(d.start)), "end": .string(Dates.format(d.end)),
                                                              "attendees": .array(d.attendees.map(JSON.string)), "source": "screenshot", "external_id": .string(ext)],
                                          CommandContext(actor: actor, reason: reason)))
        }
        return out
    }
}
