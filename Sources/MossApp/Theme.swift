import SwiftUI
import AppKit
import CoreText

/// Paper and ink, one moss green. Stone is your words; moss is anything the app wrote or did; lichen is a selection.
enum Theme {
    static let paper = Color(hex: 0xF8F7F3)
    static let stone = Color(hex: 0x1E211C)
    static let moss = Color(hex: 0x4F6B3A)
    static let lichen = Color(hex: 0xDDE3D0)
    static let bark = Color(hex: 0x8A8880)
    static let ink2 = Color(hex: 0x55584F)
    static let ink3 = Color(hex: 0x4A4A4F)
    static let rule = Color(hex: 0xECEAE3)
    static let border = Color(hex: 0xDDDBD3)
    static let syntax = Color(hex: 0xB8B5AC)

    enum NS {
        static let paper = NSColor(hex: 0xF8F7F3)
        static let stone = NSColor(hex: 0x1E211C)
        static let moss = NSColor(hex: 0x4F6B3A)
        static let lichen = NSColor(hex: 0xDDE3D0)
        static let bark = NSColor(hex: 0x8A8880)
        static let syntax = NSColor(hex: 0xB8B5AC)
        static let dim = NSColor(hex: 0xB8B5AC)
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
            .font(Theme.sans(13, filled ? .semibold : .regular))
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
