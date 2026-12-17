import Foundation
import os
import UIKit

/// Gives memory back when nowfrog goes to the background or iOS warns about memory.
///
/// With Music playing, nowfrog keeps running in the background, and iOS terminates a background app to make room for
/// the one in front, largest footprint first: decoded images held in the in-memory caches (Photos alone allows a few
/// hundred MB) made nowfrog that app, so the music stopped after a few minutes in another app and nowfrog started
/// from scratch when reopened. Every image cache registers here and is emptied on `didEnterBackground` and on a memory
/// warning; the images come back from disk (or the network) as the screens ask for them again.
enum MemoryTrim {
    private static let entries = OSAllocatedUnfairLock<[@Sendable () -> Bool]>(initialState: [])

    /// Starts listening (once, from the app's launch).
    @MainActor static func install() {
        let nc = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
            _ = nc.addObserver(forName: name, object: nil, queue: nil) { _ in trim() }
        }
    }

    /// Empties `cache` whenever memory is trimmed (held weakly).
    static func register<Key: AnyObject, Value: AnyObject>(_ cache: NSCache<Key, Value>) {
        let ref = WeakCache(cache)
        add { ref.purge() }
    }

    /// Runs `action` whenever memory is trimmed while it returns true; false = its owner is gone, it is dropped.
    static func add(_ action: @escaping @Sendable () -> Bool) {
        entries.withLock { $0.append(action) }
    }

    /// Runs every action now (any thread).
    static func trim() {
        let list = entries.withLock { $0 }
        let alive = list.map { $0() }
        guard alive.contains(false) else { return }
        // drops the actions whose owner is gone (only those of this pass: added meanwhile ones stay)
        entries.withLock { current in
            var keep: [@Sendable () -> Bool] = []
            for (i, action) in current.enumerated() where i >= alive.count || alive[i] { keep.append(action) }
            current = keep
        }
    }
}

/// An NSCache held weakly (NSCache is thread-safe).
private final class WeakCache<Key: AnyObject, Value: AnyObject>: @unchecked Sendable {
    weak var cache: NSCache<Key, Value>?
    init(_ cache: NSCache<Key, Value>) { self.cache = cache }

    func purge() -> Bool {
        guard let cache else { return false }
        cache.removeAllObjects()
        return true
    }
}
