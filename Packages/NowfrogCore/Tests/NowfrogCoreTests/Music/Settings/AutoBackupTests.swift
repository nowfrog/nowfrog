import Foundation
import XCTest
@testable import NowfrogCore

/// Hand-driven clock and timers: `advance` fires the due timers in order and waits for each one to finish.
final class FakeTimers: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    private var timers: [(id: Int, at: Int64, fire: @Sendable () async -> Void)] = []
    private var nextId = 0

    init(now: Int64) { current = now }

    var now: Int64 { lock.withLock { current } }

    var api: AutoBackupTimers {
        AutoBackupTimers(now: { [self] in self.now }, set: { [self] ms, fire in
            let id: Int = self.lock.withLock {
                self.nextId += 1
                self.timers.append((self.nextId, self.current + ms, fire))
                return self.nextId
            }
            return { [self] in self.lock.withLock { self.timers.removeAll { $0.id == id } } }
        })
    }

    func advance(_ ms: Int64) async {
        let target = lock.withLock { current + ms }
        while true {
            let due: (@Sendable () async -> Void)? = lock.withLock {
                guard let next = timers.filter({ $0.at <= target }).min(by: { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }) else { return nil }
                timers.removeAll { $0.id == next.id }
                current = max(current, next.at)
                return next.fire
            }
            guard let due else { break }
            await due()
        }
        lock.withLock { current = max(current, target) }
    }
}

/// Backups recorded with their time; optionally failing or held until released.
actor BackupProbe {
    var runs: [Int64] = []
    var errors: [String] = []
    var fail = false
    var hold = false
    var active = 0
    var maxActive = 0
    var finished = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func setFail(_ f: Bool) { fail = f }
    func setHold(_ h: Bool) { hold = h }

    func run(at now: Int64) async throws {
        active += 1
        maxActive = max(maxActive, active)
        runs.append(now)
        for (n, c) in startWaiters where runs.count >= n { c.resume() }
        startWaiters.removeAll { runs.count >= $0.0 }
        if hold { await withCheckedContinuation { waiters.append($0) } }
        active -= 1
        finished += 1
        if fail { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "cartella non raggiungibile"]) }
    }

    /// Lets the oldest held backup finish.
    func release() { if !waiters.isEmpty { waiters.removeFirst().resume() } }

    /// Returns once `n` backups have started.
    func started(_ n: Int) async {
        if runs.count >= n { return }
        await withCheckedContinuation { startWaiters.append((n, $0)) }
    }

    func error(_ e: String) { errors.append(e) }
}

final class AutoBackupTests: XCTestCase {
    let sec: Int64 = 1000
    var min: Int64 { 60 * sec }
    var hour: Int64 { 60 * min }
    var start: Int64 { 10 * hour }

    let it = SFTranslator(language: .it, locale: "it-IT")

    private func make(_ timers: FakeTimers, _ probe: BackupProbe, lastRunAt: Int64? = nil, tr: SFTranslator? = nil) -> AutoBackup {
        AutoBackup(backup: { [timers] in try await probe.run(at: timers.now) }, timers: timers.api, lastRunAt: lastRunAt,
                   onError: { e in Task { await probe.error(e.localizedDescription) } }, translator: tr ?? it)
    }

    private func elapsed(_ probe: BackupProbe) async -> [Int64] { await probe.runs.map { $0 - start } }

    func testValues() {
        XCTAssertEqual(AutoBackup.debounceMs, 30 * sec)
        XCTAssertEqual(AutoBackup.maxWaitMs, 5 * min)
        XCTAssertEqual(AutoBackup.minIntervalMs, hour)
    }

    func testMaxWaitContinuousChangesDoNotPostponeBeyondFiveMinutes() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        var t: Int64 = 0
        while t < 12 * min {
            await auto.changed()
            await timers.advance(20 * sec)
            t += 20 * sec
        }
        let first = await elapsed(probe)
        XCTAssertEqual(first, [5 * min])
        await timers.advance(hour)
        let both = await elapsed(probe)
        XCTAssertEqual(both, [5 * min, 5 * min + hour])
    }

    func testMaxWaitWithinTheHourlyLimitTheLaterWins() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe, lastRunAt: start - 50 * min)
        var t: Int64 = 0
        while t < 20 * min {
            await auto.changed()
            await timers.advance(20 * sec)
            t += 20 * sec
        }
        let runs = await elapsed(probe)
        XCTAssertEqual(runs, [10 * min])
    }

    func testNoChangeNoBackup() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        _ = make(timers, probe)
        await timers.advance(3 * hour)
        let runs = await probe.runs
        XCTAssertEqual(runs, [])
    }

    func testDebounceCloseChangesBecomeOneBackup() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        await auto.changed(); await timers.advance(20 * sec)
        await auto.changed(); await timers.advance(20 * sec)
        await auto.changed(); await timers.advance(29 * sec)
        var runs = await probe.runs
        XCTAssertEqual(runs, [])
        await timers.advance(1 * sec)
        let e = await elapsed(probe)
        XCTAssertEqual(e, [70 * sec])
        await timers.advance(3 * hour)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
    }

    func testHourlyLimitAChangeAfterABackupWaitsForTheHour() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        await auto.changed()
        await timers.advance(30 * sec)
        await timers.advance(10 * min)
        await auto.changed()
        await timers.advance(30 * sec)
        let one = await probe.runs.count
        XCTAssertEqual(one, 1)
        await auto.changed()
        await timers.advance(hour)
        let e = await elapsed(probe)
        XCTAssertEqual(e, [30 * sec, 30 * sec + hour])
    }

    func testHourlyLimitFromThePreviousSession() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe, lastRunAt: start - 50 * min)
        await auto.changed()
        await timers.advance(9 * min)
        let none = await probe.runs
        XCTAssertEqual(none, [])
        await timers.advance(1 * min)
        let e = await elapsed(probe)
        XCTAssertEqual(e, [10 * min])
    }

    func testFlushBacksUpAPendingChangeWithinTheHourlyLimit() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        await auto.flush()
        var runs = await probe.runs
        XCTAssertEqual(runs, [])
        await auto.changed()
        await timers.advance(5 * sec)
        await auto.flush()
        var e = await elapsed(probe)
        XCTAssertEqual(e, [5 * sec])
        await timers.advance(min)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        await auto.changed()
        await auto.flush()
        runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        await timers.advance(hour)
        e = await elapsed(probe)
        XCTAssertEqual(e, [5 * sec, 5 * sec + hour])
    }

    func testSilentErrorsRetryAfterAnHour() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        await probe.setFail(true)
        let auto = make(timers, probe)
        await auto.changed()
        await timers.advance(30 * sec)
        var runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        await settle { await probe.errors.count == 1 }
        await probe.setFail(false)
        await timers.advance(hour)
        let e = await elapsed(probe)
        XCTAssertEqual(e, [30 * sec, 30 * sec + hour])
        let errors = await probe.errors
        XCTAssertEqual(errors.count, 1)
        await timers.advance(3 * hour)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 2)
    }

    func testRunNowIgnoresTheHourlyLimitThrowsAndCounts() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        await auto.changed()
        await timers.advance(30 * sec)
        try? await auto.runNow()
        var runs = await probe.runs
        XCTAssertEqual(runs.count, 2)
        await probe.setFail(true)
        do {
            try await auto.runNow()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "cartella non raggiungibile")
        }
        await probe.setFail(false)
        let errors = await probe.errors
        XCTAssertEqual(errors, [])
        await auto.changed()
        await timers.advance(59 * min)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 3)
        await timers.advance(1 * min)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 4)
    }

    func testNeverTwoBackupsAtOnce() async throws {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        await probe.setHold(true)
        let auto = make(timers, probe)
        await auto.changed()
        let step = 30 * sec
        let tick = Task { [timers] in await timers.advance(step) }
        await probe.started(1)
        let manual = Task { try await auto.runNow() }
        try await Task.sleep(nanoseconds: 50_000_000)
        var runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        await probe.release()
        await tick.value
        await probe.started(2)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 2)
        await probe.release()
        try await manual.value
        let maxActive = await probe.maxActive
        XCTAssertEqual(maxActive, 1)
    }

    /// Regression (hung the Windows core run, timed out macOS CI once): a `runNow` waiting for the running backup could
    /// get the actor before that backup's own `execute` cleared `running`; it then awaited the finished task again, which
    /// returns without suspending, and spun forever holding the actor. Repeated, with the order pushed by priorities.
    func testWaitingForTheRunningBackupNeverSpins() async {
        let start = start
        let done = await finishes(withinSeconds: 30) {
            for round in 0..<100 {
                let timers = FakeTimers(now: start), probe = BackupProbe()
                await probe.setHold(true)
                let auto = AutoBackup(backup: { [timers] in try await probe.run(at: timers.now) }, timers: timers.api,
                                      translator: SFTranslator(language: .it, locale: "it-IT"))
                await auto.changed()
                let tick = Task(priority: .background) { [timers] in await timers.advance(AutoBackup.debounceMs) }
                await probe.started(1)
                let manual = Task(priority: .high) { try await auto.runNow() }
                await probe.setHold(false)
                await probe.release()
                await tick.value
                try? await manual.value
                let runs = await probe.runs.count, maxActive = await probe.maxActive
                XCTAssertEqual(runs, 2, "round \(round)")
                XCTAssertEqual(maxActive, 1, "round \(round)")
            }
        }
        XCTAssertTrue(done, "AutoBackup hung waiting for a backup that had already finished")
    }

    func testSuspendWaitsForTheRunningBackupBlocksNewOnesAndResumeReschedules() async throws {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        await probe.setHold(true)
        let auto = make(timers, probe)
        await auto.changed()
        let step = 30 * sec
        let tick = Task { [timers] in await timers.advance(step) }
        await probe.started(1)
        let flag = HeldFlag()
        let suspending = Task { () -> @Sendable () async -> Void in
            let r = await auto.suspend()
            await flag.set()
            return r
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await flag.value
        XCTAssertFalse(early)
        await probe.release()
        let resume = await suspending.value
        await tick.value
        let finished = await probe.finished
        XCTAssertEqual(finished, 1)
        await auto.changed()
        await auto.flush()
        await timers.advance(3 * hour)
        var runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        do {
            try await auto.runNow()
            XCTFail("expected the suspended error")
        } catch {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("ripristino"), error.localizedDescription)
        }
        await resume()
        await resume()
        await probe.setHold(false)
        await timers.advance(30 * sec)
        runs = await probe.runs
        XCTAssertEqual(runs.count, 2)
    }

    func testSuspendWhileRunNowWaitsRunNowDoesNotStart() async throws {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        await probe.setHold(true)
        let auto = make(timers, probe)
        await auto.changed()
        let step = 30 * sec
        let tick = Task { [timers] in await timers.advance(step) }
        await probe.started(1)
        let manual = Task { () -> String in
            do { try await auto.runNow(); return "ok" } catch { return error.localizedDescription }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        let suspending = Task { await auto.suspend() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await probe.release()
        let resume = await suspending.value
        let outcome = await manual.value
        XCTAssertTrue(outcome.lowercased().contains("ripristino"), outcome)
        let runs = await probe.runs
        XCTAssertEqual(runs.count, 1)
        await resume()
        await tick.value
    }

    func testDisposeStopsTheTimers() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe)
        await auto.changed()
        await auto.dispose()
        await timers.advance(hour)
        let runs = await probe.runs
        XCTAssertEqual(runs, [])
    }

    func testSuspendedMessageInEnglish() async {
        let timers = FakeTimers(now: start), probe = BackupProbe()
        let auto = make(timers, probe, tr: SFTranslator(language: .en, locale: "en-US"))
        let resume = await auto.suspend()
        do {
            try await auto.runNow()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "A restore is in progress, so the backup didn’t run.")
        }
        await resume()
        await auto.dispose()
    }

    /// Waits (briefly) for a condition set by a detached task.
    private func settle(_ ok: @escaping () async -> Bool) async {
        for _ in 0..<200 where !(await ok()) { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// True when `body` finishes in time: a hang fails the test instead of blocking the whole run.
    private func finishes(withinSeconds seconds: UInt64, _ body: @escaping @Sendable () async -> Void) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce(c)
            Task { await body(); once.resume(true) }
            Task { try? await Task.sleep(nanoseconds: seconds * 1_000_000_000); once.resume(false) }
        }
    }
}

/// Resumes its continuation the first time only.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
    func resume(_ value: Bool) {
        let c: CheckedContinuation<Bool, Never>? = lock.withLock { defer { continuation = nil }; return continuation }
        c?.resume(returning: value)
    }
}

actor HeldFlag {
    var value = false
    func set() { value = true }
}
