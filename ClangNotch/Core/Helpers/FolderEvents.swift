import CoreServices
import Foundation

/// Tells when files under some folders are written, made, renamed or removed (FSEvents, one
/// event per file), so what was read on a timer is read when it changes. The paths come on the
/// main queue, a moment after the first change (`latency`), the changes of that moment together.
final class FolderEvents {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    /// nil when none of the folders exists or the stream can't start: the caller keeps its timer.
    init?(folders: [String], latency: TimeInterval, onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
        let folders = folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !folders.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            Unmanaged<FolderEvents>.fromOpaque(info).takeUnretainedValue().onChange(paths)
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(nil, callback, &context, folders as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
