import AppKit

extension NSAttributedString.Key {
    /// Per-paragraph block state, so a restyle can start anywhere without rescanning from the top.
    static let mossBlock = NSAttributedString.Key("mossBlock")
}

/// Where a paragraph sits relative to fenced code. Stored on every character of the paragraph.
enum BlockState: Int {
    case normal = 0, fenceOpen = 1, code = 2, fenceClose = 3
    /// Whether the paragraph after this one starts inside a code block.
    var exitsInCode: Bool { self == .fenceOpen || self == .code }
    /// Whether this paragraph was styled as starting inside a code block.
    var enteredInCode: Bool { self == .code || self == .fenceClose }
}

/// Quiet Markdown: syntax characters stay in the text in a lighter ink; nothing is hidden or rewritten.
/// Styles one paragraph at a time so typing only touches the paragraph you are in.
@MainActor
final class MarkdownStyler {
    nonisolated static let bodySize: CGFloat = 17
    nonisolated static let lineHeight: CGFloat = 17 * 1.75

    let body = Theme.monoNS(MarkdownStyler.bodySize)
    let bold = Theme.monoNS(MarkdownStyler.bodySize, weight: .semibold)
    let italic = Theme.monoNS(MarkdownStyler.bodySize, italic: true)
    let h1 = Theme.monoNS(24, weight: .semibold)
    let h2 = Theme.monoNS(MarkdownStyler.bodySize, weight: .semibold)
    let code = Theme.monoNS(15)

    let ink = NSColor(hex: 0x1E211C)
    let ink2 = NSColor(hex: 0x55584F)
    let syntax = Theme.NS.syntax
    let bark = Theme.NS.bark
    let codeBackground = NSColor(hex: 0xEEECE5)

    let charWidth: CGFloat
    private var styleCache: [Int: NSParagraphStyle] = [:]

    init() {
        charWidth = (" " as NSString).size(withAttributes: [.font: body]).width
    }

    /// Fixed line spacing that gives ~1.75 line height for body text while keeping the caret text-height.
    private func paragraphStyle(indentChars: Int, size: CGFloat = MarkdownStyler.bodySize) -> NSParagraphStyle {
        let key = indentChars * 1000 + Int(size)
        if let s = styleCache[key] { return s }
        let p = NSMutableParagraphStyle()
        let f = size == MarkdownStyler.bodySize ? body : Theme.monoNS(size)
        let natural = f.ascender - f.descender + f.leading
        p.lineSpacing = max(2, MarkdownStyler.lineHeight - natural)
        p.headIndent = CGFloat(indentChars) * charWidth
        p.lineBreakMode = .byWordWrapping
        styleCache[key] = p
        return p
    }

    var typingAttributes: [NSAttributedString.Key: Any] {
        [.font: body, .foregroundColor: ink, .paragraphStyle: paragraphStyle(indentChars: 0), .mossBlock: BlockState.normal.rawValue]
    }

    // MARK: whole document (on open)

    func styled(_ text: String) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: typingAttributes)
        let s = out.mutableString
        out.beginEditing()
        var loc = 0
        var inCode = false
        let len = s.length
        while loc < len {
            let r = s.paragraphRange(for: NSRange(location: loc, length: 0))
            inCode = style(out, s, paragraph: r, inCode: inCode).exitsInCode
            loc = NSMaxRange(r)
        }
        out.endEditing()
        return out
    }

    // MARK: incremental (on edit)

    /// Restyles the paragraphs touched by `edited`, then keeps going only while a code fence changed what follows.
    @discardableResult
    func restyle(_ storage: NSTextStorage, edited: NSRange) -> NSRange {
        let s = storage.mutableString
        let len = s.length
        guard len > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = NSRange(location: min(edited.location, len), length: min(edited.length, len - min(edited.location, len)))
        let first = s.paragraphRange(for: clamped)
        var inCode = false
        if first.location > 0, let raw = storage.attribute(.mossBlock, at: first.location - 1, effectiveRange: nil) as? Int,
           let st = BlockState(rawValue: raw) {
            inCode = st.exitsInCode
        }
        var loc = first.location
        let mustReach = NSMaxRange(first)
        while loc < len {
            let r = s.paragraphRange(for: NSRange(location: loc, length: 0))
            inCode = style(storage, s, paragraph: r, inCode: inCode).exitsInCode
            loc = NSMaxRange(r)
            if loc >= mustReach, loc < len {
                // Stop once the next paragraph was already styled with the same code state we now hand it.
                if let raw = storage.attribute(.mossBlock, at: loc, effectiveRange: nil) as? Int,
                   let next = BlockState(rawValue: raw), next.enteredInCode == inCode { break }
            }
        }
        return NSRange(location: first.location, length: loc - first.location)
    }

    // MARK: one paragraph

    @discardableResult
    func style(_ a: NSMutableAttributedString, _ s: NSMutableString, paragraph r: NSRange, inCode: Bool) -> BlockState {
        // Content range: the paragraph without its line terminator.
        var contentLen = r.length
        while contentLen > 0 {
            let c = s.character(at: r.location + contentLen - 1)
            if c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 { contentLen -= 1 } else { break }
        }
        let content = NSRange(location: r.location, length: contentLen)
        let line = s.substring(with: content) as NSString
        let isFence = Self.isFence(line)

        if inCode || isFence {
            let state: BlockState = inCode ? (isFence ? .fenceClose : .code) : .fenceOpen
            a.setAttributes([.font: isFence ? body : code, .foregroundColor: isFence ? syntax : ink2,
                             .paragraphStyle: paragraphStyle(indentChars: 0), .mossBlock: state.rawValue], range: r)
            return state
        }

        let full = NSRange(location: 0, length: line.length)
        var font = body
        var color = ink
        var indent = 0
        var inlineFrom = 0
        var marks: [NSRange] = []          // syntax ranges, relative to the line
        var italicBody = false

        if let m = Self.heading.firstMatch(in: line as String, range: full) {
            let level = m.range(at: 1).length
            font = level == 1 ? h1 : h2
            marks.append(m.range)
            inlineFrom = m.range.length
        } else if Self.rule.firstMatch(in: line as String, range: full) != nil {
            marks.append(full)
            inlineFrom = line.length
        } else if let m = Self.task.firstMatch(in: line as String, range: full) {
            marks.append(m.range)
            indent = m.range.length
            inlineFrom = m.range.length
            let box = line.substring(with: m.range(at: 3))
            if box == "x" || box == "X" { color = bark }
        } else if let m = Self.list.firstMatch(in: line as String, range: full) {
            marks.append(m.range)
            indent = m.range.length
            inlineFrom = m.range.length
        } else if let m = Self.quote.firstMatch(in: line as String, range: full) {
            marks.append(m.range)
            indent = m.range.length
            inlineFrom = m.range.length
            italicBody = true
            color = ink2
        }

        a.setAttributes([.font: italicBody ? italic : font, .foregroundColor: color,
                         .paragraphStyle: paragraphStyle(indentChars: indent), .mossBlock: BlockState.normal.rawValue], range: r)
        let base = r.location
        func abs(_ rel: NSRange) -> NSRange { NSRange(location: base + rel.location, length: rel.length) }
        for m in marks { a.addAttribute(.foregroundColor, value: syntax, range: abs(m)) }

        guard inlineFrom < line.length else { return .normal }
        let inlineRange = NSRange(location: inlineFrom, length: line.length - inlineFrom)
        let str = line as String
        let isHeading = font !== body

        // Inline code first; nothing else styles inside it.
        var codeSpans: [NSRange] = []
        for m in Self.inlineCode.matches(in: str, range: inlineRange) {
            codeSpans.append(m.range)
            let ticks = m.range(at: 1).length
            a.addAttributes([.backgroundColor: codeBackground, .foregroundColor: ink2], range: abs(m.range))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: m.range.location, length: ticks)))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: NSMaxRange(m.range) - ticks, length: ticks)))
        }
        func free(_ r: NSRange) -> Bool { !codeSpans.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in Self.boldRx.matches(in: str, range: inlineRange) where free(m.range) {
            let delim = m.range(at: 1).length
            if !isHeading { a.addAttribute(.font, value: bold, range: abs(m.range(at: 2))) }
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: m.range.location, length: delim)))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: NSMaxRange(m.range) - delim, length: delim)))
        }
        for m in Self.italicRx.matches(in: str, range: inlineRange) where free(m.range) {
            let inner = m.range(at: 2)
            // Inside bold, keep the bold weight (Plex Mono ships no semibold italic here).
            let cur = a.attribute(.font, at: base + inner.location, effectiveRange: nil) as? NSFont
            if !isHeading, cur === body || cur == nil { a.addAttribute(.font, value: italic, range: abs(inner)) }
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: m.range.location, length: 1)))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: NSMaxRange(m.range) - 1, length: 1)))
        }
        for m in Self.wikiRx.matches(in: str, range: inlineRange) where free(m.range) {
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: m.range.location, length: 2)))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: NSMaxRange(m.range) - 2, length: 2)))
            a.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: syntax], range: abs(m.range(at: 1)))
        }
        for m in Self.linkRx.matches(in: str, range: inlineRange) where free(m.range) {
            let text = m.range(at: 1)
            a.addAttribute(.foregroundColor, value: syntax, range: abs(NSRange(location: m.range.location, length: 1)))
            let tail = NSRange(location: NSMaxRange(text), length: NSMaxRange(m.range) - NSMaxRange(text))
            a.addAttribute(.foregroundColor, value: syntax, range: abs(tail))
            a.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: syntax], range: abs(text))
        }
        for m in Self.autoLinkRx.matches(in: str, range: inlineRange) where free(m.range) {
            a.addAttribute(.foregroundColor, value: syntax, range: abs(m.range))
        }
        return .normal
    }

    // MARK: patterns

    static func isFence(_ line: NSString) -> Bool {
        var i = 0
        while i < line.length, i < 4, line.character(at: i) == 0x20 { i += 1 }
        guard line.length - i >= 3 else { return false }
        let c = line.character(at: i)
        guard c == 0x60 || c == 0x7E else { return false }   // ` or ~
        return line.character(at: i + 1) == c && line.character(at: i + 2) == c
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    static let heading = rx(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
    static let rule = rx(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    static let task = rx(#"^([ \t]*)([-*+]|\d+[.)])[ \t]+\[([ xX])\](?:[ \t]+|$)"#)
    static let list = rx(#"^([ \t]*)([-*+]|\d+[.)])(?:[ \t]+|$)"#)
    static let quote = rx(#"^(?:[ \t]*>[ \t]?)+"#)
    static let inlineCode = rx(#"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    static let boldRx = rx(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italicRx = rx(#"(?<![*_\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*_\w])"#)
    static let wikiRx = rx(#"\[\[([^\[\]\n]+)\]\]"#)
    static let linkRx = rx(#"(?<!\[)\[([^\[\]\n]+)\]\(([^)\s]*)(?:\s+"[^"]*")?\)"#)
    static let autoLinkRx = rx(#"<https?://[^>\s]+>"#)
}
