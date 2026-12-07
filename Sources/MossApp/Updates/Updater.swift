import AppKit
import Sparkle

/// Sparkle updates for published builds. Local and CI development bundles set
/// `MossUpdatesEnabled` to false, so a published release never replaces them.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()

    private var controller: SPUStandardUpdaterController?

    /// True when this bundle was built for distribution (Developer ID, notarized).
    static var isEnabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "MossUpdatesEnabled") as? Bool == true
    }

    func start() {
        guard controller == nil, Self.isEnabled else { return }
        // Sparkle asks the app to terminate normally before installing, so the
        // usual applicationShouldTerminate path flushes pending writes first.
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func checkForUpdates() {
        if let controller {
            controller.checkForUpdates(nil)
        } else {
            explainDevelopmentBuild()
        }
    }

    private func explainDevelopmentBuild() {
        let alert = NSAlert()
        alert.messageText = "Development builds don't update"
        alert.informativeText = "This is a local development build of Moss. Install a published release to receive updates."
        alert.runModal()
    }
}
