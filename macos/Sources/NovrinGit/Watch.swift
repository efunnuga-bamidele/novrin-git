import CoreServices
import Foundation

/// macOS says when something in these folders changes. Nothing is asked again and again.
@MainActor final class Watch {
    private var stream: FSEventStreamRef?
    private final class Call { weak var watch: Watch?; let go: @MainActor () -> Void; init(_ g: @escaping @MainActor () -> Void) { go = g } }
    init(_ folders: [String], _ go: @escaping @MainActor () -> Void) {
        let call = Call(go)
        var c = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(call).toOpaque(), retain: { p in p.map { UnsafeRawPointer(Unmanaged<AnyObject>.fromOpaque($0).retain().toOpaque()) } }, release: { p in p.map { Unmanaged<AnyObject>.fromOpaque($0).release() } }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            let c = Unmanaged<Call>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { c.go() }
        }, &c, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }
    func end() { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil } }
}
