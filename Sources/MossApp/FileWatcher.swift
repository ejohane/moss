import Foundation
import CoreServices

/// Watches the notes folder with FSEvents so edits made in other editors (or by git) show up at once.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let root: URL
    private let onChange: ([String]) -> Void

    init(root: URL, onChange: @escaping ([String]) -> Void) {
        self.root = root.standardizedFileURL
        self.onChange = onChange
        start()
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }

    private func start() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let base = me.root.path.hasSuffix("/") ? me.root.path : me.root.path + "/"
            let rel = arr.prefix(count).compactMap { p -> String? in
                let std = URL(fileURLWithPath: p).standardizedFileURL.path
                guard std.hasPrefix(base) else {
                    // FSEvents may report /private/var paths for /var; compare by suffix
                    if let r = std.range(of: me.root.lastPathComponent + "/") { return String(std[r.upperBound...]) }
                    return nil
                }
                return String(std.dropFirst(base.count))
            }
            if !rel.isEmpty { me.onChange(rel) }
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }
}
