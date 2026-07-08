import Foundation
import CoreServices

/// Watches a repo folder for changes from **any** process — the user's editor saving, `git checkout`,
/// `git pull`, a formatter, a code generator — not just our own writes. Backed by FSEvents: folder-level,
/// recursive, OS-coalesced, very low overhead (one stream, no per-file descriptors). Reports the changed
/// absolute paths to `onChange`; coalescing + filtering live in `ChangeBatcher`.
///
/// `kFSEventStreamCreateFlagIgnoreSelf` drops events *our own* process generated, so we don't rebuild in
/// a loop on files we wrote — without hiding genuine external changes (a different process).
///
/// Held by the main actor but its callback fires on a private queue, so it is `@unchecked Sendable`: the
/// only shared field, `onChange`, is set before `FSEventStreamStart` and cleared after `…Stop` (which
/// drains delivery), so the callback only ever reads it inside the running window.
final class RepoWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.codebg.verbinal.fswatch")
    private var scopedURL: URL?                       // held security-scoped access (sandbox); nil in dev
    private var onChange: (@Sendable ([String]) -> Void)?

    /// FSEvents coalescing latency. Kept *below* `ChangeBatcher.quietWindow` so consecutive callbacks
    /// during one long operation re-arm the batcher and merge into a single rebuild.
    private let latency: CFTimeInterval = 0.3

    var isRunning: Bool { stream != nil }

    /// Start watching `root`. `bookmark` is a security-scoped folder bookmark whose scope is resolved and
    /// **held for the watcher's lifetime** — required in the sandboxed build (FSEvents on an out-of-
    /// container path sees nothing without it); pass nil in the dev build. Returns false if the stream
    /// could not be created.
    @discardableResult
    func start(root: String, bookmark: Data?, onChange: @escaping @Sendable ([String]) -> Void) -> Bool {
        stop()
        self.onChange = onChange
        holdScope(bookmark)

        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
                           | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, Self.callback, &ctx,
                                               [root] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               latency, flags) else {
            releaseScope(); self.onChange = nil
            return false
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        return true
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)   // no further callbacks will be scheduled after this
            FSEventStreamRelease(stream)
            self.stream = nil
            // Drain any callback already in flight on `queue` before we return — the caller frees this
            // watcher right after stop(), and the callback holds an unretained `self`. Without this
            // barrier, reopening a repo (which stops the old watcher) could use-after-free → crash.
            // Safe from the main actor: the callback only does `queue.async` onward, never blocks on us.
            queue.sync { }
        }
        // `onChange` is deliberately NOT cleared here — it's set once before the stream starts and read
        // on `queue`; mutating it now would race that read. The watcher is discarded after stop() anyway.
        releaseScope()
    }

    deinit { stop() }

    // MARK: security scope (defense-in-depth hook)
    // In production `bookmark` is nil — AppModel.holdRepoScope already holds the repo's security scope
    // process-wide, so FSEvents reaches the folder without a second hold. This path stays as an
    // optional belt-and-braces hold if a caller ever passes a bookmark.
    private func holdScope(_ bookmark: Data?) {
        guard let bookmark else { return }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        if let url, url.startAccessingSecurityScopedResource() { scopedURL = url }
    }
    private func releaseScope() {
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
    }

    // C trampoline: recover `self` from the context, bridge the CFArray<CFString> of paths, hand off.
    private static let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
        guard let info, numEvents > 0 else { return }
        let watcher = Unmanaged<RepoWatcher>.fromOpaque(info).takeUnretainedValue()
        guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
        watcher.onChange?(paths)
    }
}
