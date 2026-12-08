import Foundation

/// The discovery's "event loop": every stateful piece of `SF/src/core/discovery` runs on this one actor, as SF runs on
/// JavaScript's single thread. Requests started in order reach the source in order (tests check call order) and the
/// shared state (limiters, groups, caches) needs no locks.
@globalActor public actor DiscoveryActor {
    public static let shared = DiscoveryActor()
}

/// Timers of the discovery (SF `setTimeout` / `Date.now()`), injectable so tests move virtual time (vitest fake timers).
public protocol DiscoveryClock: Sendable {
    /// Milliseconds on this clock's timeline (SF `Date.now()` in fillDurations).
    func now() -> Double
    /// Calls `fire` on DiscoveryActor after `ms` milliseconds (`.infinity` = never), unless the timer is cancelled.
    func schedule(after ms: Double, _ fire: @escaping @DiscoveryActor @Sendable () -> Void) -> DiscoveryTimer
}

/// A scheduled timer (SF `clearTimeout`).
public final class DiscoveryTimer: Sendable {
    private let onCancel: @Sendable () -> Void
    public init(onCancel: @escaping @Sendable () -> Void) { self.onCancel = onCancel }
    public func cancel() { onCancel() }
}

/// Real time.
public struct SystemDiscoveryClock: DiscoveryClock {
    public init() {}
    public func now() -> Double { Date().timeIntervalSince1970 * 1000 }
    public func schedule(after ms: Double, _ fire: @escaping @DiscoveryActor @Sendable () -> Void) -> DiscoveryTimer {
        guard ms.isFinite else { return DiscoveryTimer {} }
        // Capped so the nanosecond count cannot overflow (1e12 ms ≈ 31 years).
        let ns = UInt64(min(max(0, ms), 1e12) * 1_000_000)
        let task = Task { @DiscoveryActor in
            do { try await Task.sleep(nanoseconds: ns) } catch { return }
            fire()
        }
        return DiscoveryTimer { task.cancel() }
    }
}

public enum DiscoveryTime {
    /// Clock of the discovery code running in this task (and in the tasks it starts). Tests bind a virtual clock with
    /// `DiscoveryTime.$clock.withValue(...)`.
    @TaskLocal public static var clock: any DiscoveryClock = SystemDiscoveryClock()
}

/// Waits `ms` on the current discovery clock.
@DiscoveryActor
public func discoverySleep(_ ms: Double) async {
    let clock = DiscoveryTime.clock
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        _ = clock.schedule(after: ms) { c.resume() }
    }
}

/// SF `Math.random`: a value in [0, 1).
public typealias DiscoveryRandom = @Sendable () -> Double

public let systemDiscoveryRandom: DiscoveryRandom = { Double.random(in: 0..<1) }

/// A value that arrives later, awaited by any number of tasks (a JavaScript promise that never rejects; failures travel
/// as `Result`).
@DiscoveryActor
final class Future<T: Sendable> {
    private var stored: T?
    private var resolved = false
    private var waiters: [CheckedContinuation<T, Never>] = []

    init() {}

    var isResolved: Bool { resolved }

    /// First call wins, like resolving a promise.
    func resolve(_ value: T) {
        guard !resolved else { return }
        resolved = true
        stored = value
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: value) }
    }

    func value() async -> T {
        if resolved, let stored { return stored }
        return await withCheckedContinuation { waiters.append($0) }
    }
}

/// SF's `deadline` promise: when it fires, gatherings stop waiting and stop starting requests.
@DiscoveryActor
public final class DiscoveryDeadline {
    public private(set) var fired = false
    private var callbacks: [@DiscoveryActor @Sendable () -> Void] = []

    public init() {}

    public func fire() {
        guard !fired else { return }
        fired = true
        let cbs = callbacks
        callbacks = []
        for cb in cbs { Task { @DiscoveryActor in cb() } }
    }

    /// `deadline.then(cb)`: runs later (never inside `fire`), also when it has already fired.
    public func onFire(_ cb: @escaping @DiscoveryActor @Sendable () -> Void) {
        if fired { Task { @DiscoveryActor in cb() } } else { callbacks.append(cb) }
    }
}

public enum DiscoveryError: Error, Equatable, Sendable {
    /// SF "Oltre il tempo massimo" (settleWithin).
    case timeout
    /// SF "raccolta conclusa": the limiter was closed before the request started.
    case gatherClosed
    /// SF "Nessun brano trovato per questa radio".
    case noTracks
}

/// Starts `op` for every item in order (a task each) and waits for all: `Promise.all(items.map(op))`.
@DiscoveryActor
func runEach<S: Sendable>(_ items: [S], _ op: @escaping @DiscoveryActor @Sendable (Int, S) async -> Void) async {
    let tasks = items.enumerated().map { i, item in Task { @DiscoveryActor in await op(i, item) } }
    for t in tasks { await t.value }
}

/// Mutable slots filled by concurrent requests (SF's sparse arrays `xs[i] = v`, then `compact`).
@DiscoveryActor
final class Slots<T: Sendable> {
    private(set) var items: [T?]
    init(_ count: Int) { items = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ v: T) { if i >= 0 && i < items.count { items[i] = v } }
    func resize(_ count: Int) { items = Array(repeating: nil, count: count) }
    var compact: [T] { items.compactMap { $0 } }
}

/// Identity token (SF compares promises with `===`).
final class DiscoveryToken: Sendable {}
