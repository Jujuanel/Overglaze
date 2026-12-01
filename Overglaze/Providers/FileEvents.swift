import CoreServices
import Foundation

/// File-level FSEvents for one directory tree, delivered on the main queue
/// with the changed paths. The kernel batches events for `latency` seconds,
/// so a burst of writes costs one callback.
final class FileEvents {
    // Released in the nonisolated deinit; set once in init.
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private let handler: ([String]) -> Void

    init?(directory: URL, latency: TimeInterval, handler: @escaping ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
            guard let info else { return }
            let changed = (unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).prefix(count)
            MainActor.assumeIsolated {
                Unmanaged<FileEvents>.fromOpaque(info).takeUnretainedValue().handler(Array(changed))
            }
        }, &context, [directory.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else {
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
