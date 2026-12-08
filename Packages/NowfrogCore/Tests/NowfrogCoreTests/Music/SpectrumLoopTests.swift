import XCTest
@testable import NowfrogCore

// SF src/state/spectrumLoop.test.ts (9 cases).

/// Fake environment: frames fired by hand, app and player state changeable.
@MainActor
private final class Env {
    var playing: Bool
    var appActive: Bool
    var playingListeners: [UUID: () -> Void] = [:]
    var appListeners: [UUID: () -> Void] = [:]
    var frames: [Int: () -> Void] = [:]
    var nextFrame = 1
    var time = 0.0
    var analysis: [Bool] = []
    var errors: [Error] = []
    var reads = 0
    enum Mode { case ok, none, fail }
    var mode = Mode.ok
    var level: UInt8 = 200
    var loop: SpectrumLoop!

    struct Failure: Error {}

    init(playing: Bool = true, appActive: Bool = true) {
        self.playing = playing
        self.appActive = appActive
        loop = SpectrumLoop(SpectrumLoopDeps(
            readSpectrum: { [unowned self] out in
                reads += 1
                switch mode {
                case .fail: throw Failure()
                case .none: return false
                case .ok:
                    for i in out.indices { out[i] = level }
                    return true
                }
            },
            setAnalysisEnabled: { [unowned self] on in analysis.append(on) },
            isPlaying: { [unowned self] in self.playing },
            onPlayingChange: { [unowned self] l in
                let id = UUID()
                playingListeners[id] = l
                return { [unowned self] in playingListeners[id] = nil }
            },
            isAppActive: { [unowned self] in self.appActive },
            onAppActiveChange: { [unowned self] l in
                let id = UUID()
                appListeners[id] = l
                return { [unowned self] in appListeners[id] = nil }
            },
            requestFrame: { [unowned self] cb in
                let id = nextFrame
                nextFrame += 1
                frames[id] = cb
                return id
            },
            cancelFrame: { [unowned self] id in frames[id] = nil },
            now: { [unowned self] in time },
            onError: { [unowned self] e in errors.append(e) }))
    }

    var listeners: Int { playingListeners.count + appListeners.count }

    /// Advances 16 ms and fires the pending frames.
    func tick() {
        time += 16
        let pending = frames.sorted { $0.key < $1.key }.map(\.value)
        frames.removeAll()
        for cb in pending { cb() }
    }

    func setPlaying(_ on: Bool) {
        playing = on
        for l in Array(playingListeners.values) { l() }
    }

    func setAppActive(_ on: Bool) {
        appActive = on
        for l in Array(appListeners.values) { l() }
    }
}

@MainActor
private final class Sink: SpectrumSink {
    struct Write: Equatable { let beat: Bool; let bars: [Double] }
    let bars: Int
    var writes: [Write] = []
    /// Identity of the written arrays: a new id only when the loop passes a new vector.
    var ids: [Int] = []
    init(_ bars: Int) { self.bars = bars }
    func write(beat: Bool, bars: SpectrumBars) {
        writes.append(Write(beat: beat, bars: bars.values))
        ids.append(bars.id)
    }
    var last: Write { writes.last! }
}

@MainActor
final class SpectrumLoopTests: XCTestCase {
    func testSeveralConsumersShareOneLoop() {
        let env = Env()
        let mini = Sink(5), full = Sink(24)
        let removeMini = env.loop.add(mini)
        let removeFull = env.loop.add(full)
        XCTAssertEqual(env.analysis, [true])
        XCTAssertEqual(env.frames.count, 1)
        env.tick()
        XCTAssertEqual(env.reads, 1)
        XCTAssertEqual(env.frames.count, 1)
        XCTAssertEqual(mini.last.bars.count, 5)
        XCTAssertEqual(full.last.bars.count, 24)
        XCTAssertGreaterThan(full.last.bars[0], 0)
        removeMini()
        XCTAssertEqual(env.analysis, [true])
        XCTAssertEqual(mini.last.bars, [0, 0, 0, 0, 0])
        removeFull()
        XCTAssertEqual(env.analysis, [true, false])
        XCTAssertEqual(env.frames.count, 0)
        XCTAssertEqual(env.listeners, 0)
    }

    func testDoesNotRunPausedOrInBackgroundAndRestarts() {
        let env = Env(playing: false)
        let s = Sink(5)
        let remove = env.loop.add(s)
        XCTAssertEqual(env.frames.count, 0)
        XCTAssertEqual(env.analysis, [])
        env.setPlaying(true)
        XCTAssertEqual(env.analysis, [true])
        env.tick()
        env.tick()
        XCTAssertEqual(env.reads, 2)
        XCTAssertGreaterThan(s.last.bars[0], 0)
        env.setAppActive(false)
        XCTAssertEqual(env.analysis, [true, false])
        XCTAssertEqual(env.frames.count, 0)
        XCTAssertEqual(s.last, .init(beat: false, bars: [0, 0, 0, 0, 0]))
        env.tick()
        XCTAssertEqual(env.reads, 2)
        env.setAppActive(true)
        XCTAssertEqual(env.frames.count, 1)
        env.setPlaying(false)
        XCTAssertEqual(env.frames.count, 0)
        remove()
        XCTAssertEqual(env.analysis, [true, false, true, false])
    }

    func testWithoutConsumersNoLoopNoListening() {
        let env = Env()
        XCTAssertEqual(env.frames.count, 0)
        XCTAssertEqual(env.listeners, 0)
        let remove = env.loop.add(Sink(3))
        XCTAssertEqual(env.listeners, 2)
        remove()
        remove()   // a second removal is harmless
        XCTAssertEqual(env.analysis, [true, false])
    }

    func testAFrameErrorDoesNotStopTheLoopForever() {
        let env = Env()
        let s = Sink(5)
        _ = env.loop.add(s)
        env.tick()
        env.mode = .fail
        env.tick()
        XCTAssertEqual(env.errors.count, 1)
        XCTAssertEqual(env.frames.count, 0)
        XCTAssertEqual(env.analysis, [true, false])
        XCTAssertEqual(s.last.bars, [0, 0, 0, 0, 0])
        // at the next player update (every second while playing) it tries again
        env.mode = .ok
        env.setPlaying(true)
        XCTAssertEqual(env.analysis, [true, false, true])
        XCTAssertEqual(env.frames.count, 1)
        env.tick()
        XCTAssertGreaterThan(s.last.bars[0], 0)
    }

    func testWithoutAReadingBarsFallSlowly() {
        let env = Env()
        let s = Sink(5)
        _ = env.loop.add(s)
        for _ in 0..<20 { env.tick() }
        let before = s.last
        env.mode = .none
        env.tick()
        let after = s.last
        XCTAssertGreaterThan(after.bars[0], 0)
        XCTAssertLessThan(after.bars[0], before.bars[0])
    }

    func testNoWriteWhenNothingChanges() {
        let env = Env()
        let s = Sink(5)
        _ = env.loop.add(s)
        // constant signal: the bars reach the level and stop
        for _ in 0..<200 { env.tick() }
        let writes = s.writes.count
        let bars = s.last.bars
        for _ in 0..<10 { env.tick() }
        XCTAssertEqual(s.writes.count, writes)
        // without a reading they fall to zero, then again no writes
        env.mode = .none
        for _ in 0..<300 { env.tick() }
        XCTAssertEqual(s.last, .init(beat: false, bars: [0, 0, 0, 0, 0]))
        let atRest = s.writes.count
        for _ in 0..<10 { env.tick() }
        XCTAssertEqual(s.writes.count, atRest)
        XCTAssertGreaterThan(bars[0], 0)
    }

    func testTheBarsVectorChangesOnlyWhenTheValuesChange() {
        let env = Env()
        let s = Sink(3)
        _ = env.loop.add(s)
        for _ in 0..<200 { env.tick() }
        let last = s.ids.last!
        XCTAssertFalse(s.ids.dropLast().contains(last))
        XCTAssertEqual(Set(s.ids).count, s.ids.count)
    }

    func testZeroBarsOnlyBeats() {
        let env = Env()
        let beats = Sink(0)
        let remove = env.loop.add(beats)
        // base above the silence threshold (bass average ≥ 0.1)
        env.level = 60
        for _ in 0..<30 { env.tick() }
        XCTAssertEqual(beats.writes, [])
        // bass jumps up: one beat, one write
        env.level = 255
        env.tick()
        XCTAssertEqual(beats.writes, [.init(beat: true, bars: [])])
        // same bass: no beat, no write
        for _ in 0..<10 { env.tick() }
        XCTAssertEqual(beats.writes.count, 1)
        // stopped and removed: nothing to bring back to zero
        env.setPlaying(false)
        remove()
        XCTAssertEqual(beats.writes.count, 1)
    }

    func testBarsAndBeatsConsumersGetTheSameBeat() {
        let env = Env()
        let full = Sink(4), beats = Sink(0)
        _ = env.loop.add(full)
        _ = env.loop.add(beats)
        env.level = 60
        for _ in 0..<30 { env.tick() }
        env.level = 255
        env.tick()
        XCTAssertTrue(full.last.beat)
        XCTAssertEqual(full.last.bars.count, 4)
        XCTAssertEqual(beats.last, .init(beat: true, bars: []))
    }
}
