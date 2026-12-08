import Foundation

/// Autoplay at the end of the queue (SF `createDiscoverySettings`, autoplay; on by default). The value changes at once;
/// it is saved one save at a time, in order, and only if the saved value really changes the player is told: off drops
/// the autoplay tracks (a radio does not change), on asks for an extension (never refreshGenerated, which would cut and
/// rebuild a radio). A failed save shows a notice and goes back to the saved value.
@MainActor
public final class AutoplaySetting {
    public struct Deps: Sendable {
        /// The saved DiscoverySettings.autoplay ("0" = off).
        public var read: @Sendable () async throws -> String?
        public var save: @Sendable (String) async throws -> Void
        /// The saved value changed: true → player.requestExtension(), false → player.dropAutoplay().
        public var applied: @MainActor @Sendable (Bool) async -> Void
        public var onSaveFailed: @MainActor @Sendable () -> Void
        public init(read: @escaping @Sendable () async throws -> String?, save: @escaping @Sendable (String) async throws -> Void,
                    applied: @escaping @MainActor @Sendable (Bool) async -> Void, onSaveFailed: @escaping @MainActor @Sendable () -> Void) {
            self.read = read; self.save = save; self.applied = applied; self.onSaveFailed = onSaveFailed
        }
    }

    private let deps: Deps
    public private(set) var on = true {
        didSet { if on != oldValue { onChange?() } }
    }
    public var onChange: (@MainActor () -> Void)?
    private var saved = true
    private var touched = false
    private var chain: Task<Void, Never>?

    public init(deps: Deps) { self.deps = deps }

    private func enqueue(_ job: @escaping @MainActor () async -> Void) async {
        let previous = chain
        let task = Task { @MainActor in
            await previous?.value
            await job()
        }
        chain = task
        await task.value
    }

    private func readSaved() async -> Bool {
        let raw = try? await deps.read()
        return (raw ?? nil) != "0"
    }

    /// Reads the saved value (once, after the services start); a change made before keeps its value.
    public func load() async {
        await enqueue { [self] in
            saved = await readSaved()
            if !touched { on = saved }
        }
    }

    /// After a restore: the saved value is shown even if the user had touched it; the player is told only if it changed.
    public func reload() async {
        await enqueue { [self] in
            let before = saved
            saved = await readSaved()
            on = saved
            if saved != before { await deps.applied(saved) }
        }
    }

    public func set(_ value: Bool) async {
        touched = true
        on = value
        await enqueue { [self] in
            if value == saved { return }
            do {
                try await deps.save(value ? "1" : "0")
            } catch {
                deps.onSaveFailed()
                if on == value { on = saved }
                return
            }
            saved = value
            await deps.applied(value)
        }
    }
}
