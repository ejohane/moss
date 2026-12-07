import Foundation

/// Links the `moss` command-line tool bundled in Moss.app into ~/.local/bin.
/// The symlink follows the app, so updates to Moss.app update the CLI too.
enum CLIInstaller {
    struct Installed: Equatable {
        /// The symlink that was created, e.g. ~/.local/bin/moss.
        let link: URL
        /// The bundled tool it points to.
        let target: URL
        /// False when ~/.local/bin is not on this process's PATH; tell the user to add it.
        let onPath: Bool
    }

    enum Failure: Error, LocalizedError {
        case missingHelper(URL)
        case notALink(URL)
        case io(String)

        var errorDescription: String? {
            switch self {
            case .missingHelper(let url): "This copy of Moss has no command-line tool at \(url.path)."
            case .notALink(let url): "\(url.path) already exists and is not a link. Move it aside and try again."
            case .io(let message): message
            }
        }
    }

    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/moss")
    }

    static var linkURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/moss")
    }

    /// Shell command equivalent, for showing the user what happens.
    static var shellCommand: String {
        "mkdir -p ~/.local/bin && ln -sf \"\(helperURL.path)\" ~/.local/bin/moss"
    }

    static func install() -> Result<Installed, Failure> {
        let fm = FileManager.default
        let target = helperURL
        let link = linkURL
        guard fm.isExecutableFile(atPath: target.path) else { return .failure(.missingHelper(target)) }
        do {
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let attributes = try? fm.attributesOfItem(atPath: link.path) {
                guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else { return .failure(.notALink(link)) }
                try fm.removeItem(at: link)
            }
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let dir = link.deletingLastPathComponent().path
        let onPath = path.split(separator: ":").contains { $0 == dir || $0 == "~/.local/bin" }
        return .success(Installed(link: link, target: target, onPath: onPath))
    }
}
