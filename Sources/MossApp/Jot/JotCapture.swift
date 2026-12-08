import SwiftUI
import MossCore

/// New jot: a blank page in zen, set like Write (Plex Mono, centred column).
/// Return starts a new line, ⌘Return saves it as a jot and goes back to Today, Esc leaves without saving.
struct JotCaptureView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var composer = JotComposer()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ZStack(alignment: .topLeading) {
                        if composer.text.isEmpty {
                            Text("What's on your mind?")
                                .font(Theme.mono(17)).foregroundStyle(Theme.syntax)
                                .allowsHitTesting(false)
                        }
                        JotInput(composer: composer, fontSize: 17, autofocus: true, page: true)
                            .frame(height: max(composer.textHeight, 26))
                    }
                    JotChipsRow(chips: composer.chips)
                }
                .frame(width: EditorController.columnWidth, alignment: .leading)
                .padding(.top, EditorController.topPadding + 40)
                .padding(.bottom, 120)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            HStack(spacing: 0) {
                Wordmark(size: 14).frame(maxWidth: .infinity, alignment: .leading)
                Text("⌘Return saves as a jot · Esc to leave").font(Theme.sans(12)).foregroundStyle(Theme.bark).fixedSize()
                Text("new jot").font(Theme.mono(12)).foregroundStyle(Theme.bark).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 24)
            .frame(height: 44)
        }
        .background(Theme.paper)
        .onAppear {
            composer.model = model
            composer.onFinish = { [weak model] in
                guard let model else { return }
                model.zen = false
                model.mode = .today
            }
            #if DEBUG
            if let s = ProcessInfo.processInfo.environment["MOSS_CAPTURE_PREFILL"] {
                composer.setText(s.replacingOccurrences(of: "\\n", with: "\n"))
                // MOSS_CAPTURE_SUBMIT=1 presses ⌘Return through the text view's own key handling.
                if ProcessInfo.processInfo.environment["MOSS_CAPTURE_SUBMIT"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        guard let tv = composer.textView, let w = tv.window,
                              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: w.windowNumber,
                                                       context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { return }
                        tv.keyDown(with: e)
                    }
                }
            }
            #endif
        }
        .onChange(of: model.revision) { composer.invalidateEntities() }
    }
}
