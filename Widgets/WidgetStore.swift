import Foundation
import NowfrogCore
import Synchronization
import os

/// How every timeline provider reads the app's files: the live file in the App Group, else the widget's own copy of
/// the last good one (in the extension's container, `WidgetFallback` decides), never an empty file over good data.
/// Decoded files are kept in memory while they are unchanged on disk, so the many providers of one reload pass decode
/// each file once (a timeline that takes too long is killed, and the widget goes blank). Problems go to the App
/// Group's diagnostics log, once per kind of problem.
enum WidgetStore {
    private struct Memo<Value: Sendable>: Sendable {
        var key: String
        var resolved: WidgetResolved<Value>
    }

    private struct State: Sendable {
        var snapshot: Memo<WidgetSnapshot>?
        var sidecar: Memo<WidgetSidecar>?
        /// The last problem logged per file, so the log isn't flooded by every provider.
        var logged: [String: String] = [:]
    }

    private static let state = Mutex(State())

    static func snapshot() -> WidgetResolved<WidgetSnapshot> {
        watchMemory()
        return load(name: WidgetSnapshot.fileName, live: WidgetContainer.snapshotURL(), codec: WidgetFallback.snapshot,
                    get: { $0.snapshot }, set: { $0.snapshot = $1 })
    }

    static func sidecar() -> WidgetResolved<WidgetSidecar> {
        watchMemory()
        return load(name: WidgetSidecar.fileName, live: WidgetContainer.sidecarURL(), codec: WidgetFallback.sidecar,
                    get: { $0.sidecar }, set: { $0.sidecar = $1 })
    }

    private static func load<Value: Sendable>(name: String, live url: URL?, codec: WidgetFallback.Codec<Value>,
                                              get: (State) -> Memo<Value>?,
                                              set: (inout State, Memo<Value>) -> Void) -> WidgetResolved<Value> {
        let cacheURL = cacheDirectory()?.appendingPathComponent(name)
        // unchanged live file and copy: the decoded value from before
        let key = fileKey(url) + "|" + fileKey(cacheURL)
        if let memo = state.withLock({ get($0) }), memo.key == key { return memo.resolved }

        let resolved = WidgetFallback.resolve(live: WidgetContainer.read(url), cache: WidgetContainer.read(cacheURL),
                                              codec: codec)
        if let data = resolved.cacheUpdate, let cacheURL {
            do {
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                // readable before the first unlock (what the Lock Screen widgets show anyway): the copy is what the
                // widget falls back to exactly when the App Group's file is locked
                try data.write(to: cacheURL, options: [.atomic, .noFileProtection])
            } catch {
                log("could not keep a copy of \(name): \(error.localizedDescription)", source: name)
            }
        }
        // only a good read is kept: a locked file has the same date and size once the phone is unlocked
        if resolved.origin == .live && resolved.problem == nil {
            let after = fileKey(url) + "|" + fileKey(cacheURL)
            var kept = resolved
            kept.cacheUpdate = nil
            state.withLock { set(&$0, Memo(key: after, resolved: kept)) }
        }
        let problem = resolved.problem.map { "\(name): \($0) → \(resolved.origin.rawValue)" }
        let changed = state.withLock { s -> Bool in
            let previous = s.logged[name]
            s.logged[name] = problem ?? ""
            return previous != (problem ?? "")
        }
        if changed, let problem { log(problem, source: "read") }
        return resolved
    }

    /// The file's modification time and size ("-" when it can't be seen).
    private static func fileKey(_ url: URL?) -> String {
        guard let url, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "-" }
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return "\(date)-\(size)"
    }

    /// The extension's own container (not the App Group): `Library/Application Support/WidgetCache`.
    static func cacheDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("WidgetCache", isDirectory: true)
    }

    // MARK: Diagnostics

    static func log(_ message: String, source: String) {
        guard let url = WidgetContainer.diagnosticsURL() else { return }
        WidgetDiagnostics.append(message, source: source, to: url)
    }

    /// Free memory below a quarter of the ~30 MB budget is worth a line in the log.
    static func noteMemory(_ when: String) {
        let free = os_proc_available_memory()
        guard free > 0, free < 8 * 1024 * 1024 else { return }
        log("low memory \(when): \(free / 1024) KB free", source: "memory")
    }

    nonisolated(unsafe) private static let pressure: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler {
            WidgetImageFile.purge()
            log("memory pressure: \(os_proc_available_memory() / 1024) KB free", source: "memory")
        }
        source.resume()
        return source
    }()

    private static func watchMemory() {
        _ = pressure
    }
}
