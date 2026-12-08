/// Optimistic library switch (Save album, Follow, Like): `SF/src/core/library/toggle.ts`.
/// `desired` is shown until the library confirms it; writes are numbered so a superseded failure does not undo a
/// newer choice; after the last write the optimistic state lasts until the read that follows it (`clearAtVersion`).
public struct ToggleState: Equatable, Sendable {
    public var desired: Bool?
    public var lastSeq = 0
    public var inflight = 0
    public var clearAtVersion: Int?

    public static let idle = ToggleState()

    public init(desired: Bool? = nil, lastSeq: Int = 0, inflight: Int = 0, clearAtVersion: Int? = nil) {
        self.desired = desired; self.lastSeq = lastSeq; self.inflight = inflight; self.clearAtVersion = clearAtVersion
    }

    public func settle(dataVersion: Int?) -> ToggleState {
        if inflight == 0, let clear = clearAtVersion, let v = dataVersion, v >= clear {
            var s = self; s.desired = nil; s.clearAtVersion = nil; return s
        }
        return self
    }

    public func shown(stored: Bool?, dataVersion: Int?) -> Bool? { settle(dataVersion: dataVersion).desired ?? stored }

    /// A tap: flips the shown value and returns the write to do; nil while the stored value is unknown.
    public func tap(stored: Bool?, dataVersion: Int?) -> (state: ToggleState, seq: Int, value: Bool)? {
        let base = settle(dataVersion: dataVersion)
        guard let current = base.desired ?? stored else { return nil }
        let seq = base.lastSeq + 1
        return (ToggleState(desired: !current, lastSeq: seq, inflight: base.inflight + 1, clearAtVersion: nil), seq, !current)
    }

    /// End of a write; `versionAfter` is the library version after the notification that follows it.
    public func settled(seq: Int, ok: Bool, versionAfter: Int) -> ToggleState {
        let left = max(0, inflight - 1)
        return ToggleState(desired: !ok && seq == lastSeq ? nil : desired, lastSeq: lastSeq, inflight: left,
                           clearAtVersion: left == 0 ? versionAfter : clearAtVersion)
    }
}
