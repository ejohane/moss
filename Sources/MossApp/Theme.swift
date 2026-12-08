import SwiftUI
import AppKit
import CoreText

/// Quiet: a gray sidebar, a white page, near-black text in two weights. Color only in small icons.
/// "paper" is the page (white); "stone" is text; "moss" is the one green.
enum Theme {
    static let paper = Color.white
    static let stone = Color(hex: 0x1A1A1A)
    static let moss = Color(hex: 0x3F7D4E)
    static let lichen = Color(hex: 0xE3EEE5)
    static let bark = Color(hex: 0x737373)
    static let ink2 = Color(hex: 0x6B6B6B)
    static let ink3 = Color(hex: 0x4A4A4A)
    static let rule = Color(hex: 0xF0F0EE)
    static let border = Color(hex: 0xE6E6E4)
    static let syntax = Color(hex: 0xA3A3A3)

    // Shell
    static let sidebar = Color(hex: 0xF4F4F3)
    static let selected = Color(hex: 0xE8E8E6)
    static let paneRing = Color(hex: 0xE8E8E6)
    static let well = Color(hex: 0xFAFAF9)
    static let cardRing = Color(hex: 0xEDEDEB)
    static let field = Color(hex: 0xF6F6F5)
    static let ring = Color(hex: 0xC4C4C2)

    // Icon colors (icons only)
    static let blue = Color(hex: 0x4A6CF7)
    static let orange = Color(hex: 0xE8743B)
    static let pink = Color(hex: 0xD9577B)

    enum NS {
        static let paper = NSColor.white
        static let sidebar = NSColor(hex: 0xF4F4F3)
        static let stone = NSColor(hex: 0x1A1A1A)
        static let moss = NSColor(hex: 0x3F7D4E)
        static let lichen = NSColor(hex: 0xE3EEE5)
        static let bark = NSColor(hex: 0x737373)
        static let syntax = NSColor(hex: 0xA3A3A3)
        static let dim = NSColor(hex: 0xA3A3A3)
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy: name = "IBMPlexMono-SemiBold"
        case .medium: name = "IBMPlexMono-Medium"
        default: name = "IBMPlexMono-Regular"
        }
        return NSFont(name: name, size: size) != nil ? .custom(name, size: size) : .system(size: size, design: .monospaced)
    }

    static func monoNS(_ size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let name = italic ? "IBMPlexMono-Italic" : weight >= .semibold ? "IBMPlexMono-SemiBold" : weight >= .medium ? "IBMPlexMono-Medium" : "IBMPlexMono-Regular"
        return NSFont(name: name, size: size) ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// Registers the bundled IBM Plex Mono (OFL). Looks in the app bundle, then next to the sources when run from SwiftPM.
    static func registerFonts() {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("Fonts")) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        var d = exe.deletingLastPathComponent()
        for _ in 0..<5 { dirs.append(d.appendingPathComponent("Resources/Fonts")); d = d.deletingLastPathComponent() }
        dirs.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Fonts"))
        for dir in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            let fonts = files.filter { $0.pathExtension == "ttf" }
            guard !fonts.isEmpty else { continue }
            for f in fonts { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
            return
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Small section label used across Today: lowercase, muted, sans.
struct SectionLabel: View {
    var text: String
    var body: some View {
        Text(text).font(Theme.sans(12, .medium)).foregroundStyle(Theme.bark).tracking(0.24)
    }
}

/// Anything the app wrote is moss green, with a hover that explains why and offers Undo / Not like this.
struct MossText: View {
    var text: String
    var size: CGFloat = 14
    var reason: String?
    var onUndo: (() -> Void)?
    var onNotLikeThis: (() -> Void)?
    @State private var hover = false

    var body: some View {
        Text(text)
            .font(Theme.sans(size))
            .foregroundStyle(Theme.moss)
            .lineSpacing(3)
            .onHover { hover = $0 }
            .popover(isPresented: Binding(get: { hover && (reason != nil || onUndo != nil) }, set: { hover = $0 }), arrowEdge: .bottom) {
                WhyPopover(reason: reason, onUndo: onUndo, onNotLikeThis: onNotLikeThis)
            }
    }
}

struct WhyPopover: View {
    var reason: String?
    var onUndo: (() -> Void)?
    var onNotLikeThis: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Moss added this").font(Theme.sans(11, .medium)).foregroundStyle(Theme.bark)
            if let reason { Text(reason).font(Theme.sans(13)).foregroundStyle(Theme.stone).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if let onUndo { Button("Undo", action: onUndo).buttonStyle(QuietButton()) }
                if let onNotLikeThis { Button("Not like this", action: onNotLikeThis).buttonStyle(QuietButton()) }
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
        .background(Theme.paper)
    }
}

struct QuietButton: ButtonStyle {
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(13, filled ? .medium : .regular))
            .foregroundStyle(filled ? Theme.paper : Theme.ink3)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(filled ? Theme.moss : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(filled ? Color.clear : Theme.border))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct Wordmark: View {
    var size: CGFloat = 22
    var body: some View {
        (Text("moss").foregroundColor(Theme.stone) + Text(".").foregroundColor(Theme.moss))
            .font(.system(size: size, weight: .semibold)).tracking(-size * 0.05)
    }
}
