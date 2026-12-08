import Foundation
@testable import NowfrogCore

// SF src/core/automix/testSignals.ts: synthetic signals for the rhythm, chroma, key and structure tests (clicks, kick,
// hi-hat, snare, voice, pink noise, held chord, chord sequences, jitter, random instants, a song with sections).
// Tests only; deterministic (seeded generator), same arguments = same samples. Float32Array stores are `Float(...)`
// of the Double expression, as in JS.
enum TestSignals {
    /// Deterministic generator (mulberry32), private copy of SF `seededRandom` (variety.ts).
    static func seededRandom(_ seed: UInt32) -> () -> Double {
        var s = seed
        return {
            s = s &+ 0x6d2b79f5
            var t = s
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296
        }
    }

    /// Click: 4 ms of white noise with exponential decay (1 ms), broadband.
    static func clickSound(_ sampleRate: Double, seed: UInt32 = 1) -> [Float] {
        let rand = seededRandom(seed)
        let n = Int(JSMath.round(0.004 * sampleRate))
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n { out[i] = Float((rand() * 2 - 1) * exp(-Double(i) / (0.001 * sampleRate))) }
        return out
    }

    /// Kick: sine falling from 120 to 45 Hz in 150 ms, with decay (40 ms).
    static func kickSound(_ sampleRate: Double) -> [Float] {
        let n = Int(JSMath.round(0.15 * sampleRate))
        var out = [Float](repeating: 0, count: n)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let hz = 45 + 75 * exp(-t / 0.03)
            phase += (2 * Double.pi * hz) / sampleRate
            out[i] = Float(sin(phase) * exp(-t / 0.04))
        }
        return out
    }

    /// Hi-hat: 40 ms of differentiated white noise (highs only), with decay (8 ms).
    static func hatSound(_ sampleRate: Double, seed: UInt32 = 2) -> [Float] {
        let rand = seededRandom(seed)
        let n = Int(JSMath.round(0.04 * sampleRate))
        var out = [Float](repeating: 0, count: n)
        var prev = 0.0
        for i in 0..<n {
            let w = rand() * 2 - 1
            out[i] = Float(0.5 * (w - prev) * exp(-Double(i) / (0.008 * sampleRate)))
            prev = w
        }
        return out
    }

    /// Dark snare: 60 ms of white noise band-passed ~300...2000 Hz (four one-pole low-passes, four high-passes), decay
    /// 15 ms; peak normalized to 1.
    static func snareBurst(_ sampleRate: Double, seed: UInt32 = 6) -> [Float] {
        let rand = seededRandom(seed)
        let n = Int(JSMath.round(0.06 * sampleRate))
        var out = [Float](repeating: 0, count: n)
        let lowAlpha = 1 - exp((-2 * Double.pi * 2000) / sampleRate)
        let highAlpha = 1 - exp((-2 * Double.pi * 300) / sampleRate)
        var lp = [0.0, 0, 0, 0]
        var hp = [0.0, 0, 0, 0]
        var peak = 0.0
        for i in 0..<n {
            var v = rand() * 2 - 1
            for p in 0..<4 {
                lp[p] += lowAlpha * (v - lp[p])
                v = lp[p]
            }
            for p in 0..<4 {
                hp[p] += highAlpha * (v - hp[p])
                v -= hp[p]
            }
            out[i] = Float(v * exp(-Double(i) / (0.015 * sampleRate)))
            if abs(Double(out[i])) > peak { peak = abs(Double(out[i])) }
        }
        if peak > 0 { for i in 0..<n { out[i] = Float(Double(out[i]) / peak) } }
        return out
    }

    /// Synthetic voice: harmonics 1...8 of f0 (1/h) with 5 Hz vibrato (±2%), 250 ms syllables with pauses.
    static func vocalLike(_ length: Int, _ sampleRate: Double, _ f0: Double, seed: UInt32 = 7) -> [Float] {
        let rand = seededRandom(seed)
        var out = [Float](repeating: 0, count: length)
        let syllable = Int(JSMath.round(0.25 * sampleRate))
        var phase = 0.0
        var pitch = f0
        var silent = false
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<length {
                let t = Double(i) / sampleRate
                let pos = i % syllable
                if pos == 0 {
                    silent = rand() < 0.25 || t.truncatingRemainder(dividingBy: 4) >= 3
                    pitch = f0 * pow(2, JSMath.round(rand() * 6 - 3) / 12)
                }
                phase += (2 * Double.pi * pitch * (1 + 0.02 * sin(2 * Double.pi * 5 * t))) / sampleRate
                if silent { continue }
                var v = 0.0
                for h in 1...8 { v += sin(Double(h) * phase) / Double(h) }
                let env = sin((Double.pi * Double(pos)) / Double(syllable))
                o[i] = Float(0.11 * env * env * v)
            }
        }
        return out
    }

    /// Beat instants (s) at bpm in [fromSec, toSec), from fromSec + offsetSec.
    static func beatTimes(_ bpm: Double, _ fromSec: Double, _ toSec: Double, _ offsetSec: Double = 0) -> [Double] {
        var times: [Double] = []
        let period = 60 / bpm
        var k = 0
        while true {
            let t = fromSec + offsetSec + Double(k) * period
            if t >= toSec { break }
            times.append(t)
            k += 1
        }
        return times
    }

    /// Adds `sound` × gain into `out` at each instant of `times` (s).
    static func addHits(_ out: inout [Float], _ sampleRate: Double, _ times: [Double], _ sound: [Float], _ gain: Double = 1) {
        let count = out.count
        out.withUnsafeMutableBufferPointer { o in
            for t in times {
                let start = Int(JSMath.round(t * sampleRate))
                var i = 0
                while i < sound.count && start + i < count {
                    if start + i >= 0 { o[start + i] = Float(Double(o[start + i]) + gain * Double(sound[i])) }
                    i += 1
                }
            }
        }
    }

    /// Stationary pink noise (Paul Kellet's filter on white noise), peak about `amp`.
    static func pinkNoise(_ length: Int, _ amp: Double, seed: UInt32 = 3) -> [Float] {
        let rand = seededRandom(seed)
        var out = [Float](repeating: 0, count: length)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<length {
                let w = rand() * 2 - 1
                b0 = 0.99886 * b0 + w * 0.0555179
                b1 = 0.99332 * b1 + w * 0.0750759
                b2 = 0.969 * b2 + w * 0.153852
                b3 = 0.8665 * b3 + w * 0.3104856
                b4 = 0.55 * b4 + w * 0.5329522
                b5 = -0.7616 * b5 - w * 0.016898
                let s1 = b0 + b1 + b2 + b3
                let s2 = s1 + b4 + b5 + b6
                o[i] = Float(amp * 0.11 * (s2 + w * 0.5362))
                b6 = w * 0.115926
            }
        }
        return out
    }

    /// Held A-minor chord (220, 261.63, 329.63 Hz, three harmonics each) with a slow ±50% tremolo at tremoloHz.
    static func heldChord(_ length: Int, _ sampleRate: Double, _ amp: Double, _ tremoloHz: Double) -> [Float] {
        let notes = [220.0, 261.63, 329.63]
        var out = [Float](repeating: 0, count: length)
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<length {
                let t = Double(i) / sampleRate
                var v = 0.0
                for f in notes {
                    for h in 1...3 { v += sin(2 * Double.pi * f * Double(h) * t) / Double(h) }
                }
                o[i] = Float((amp / 6) * v * (1 + 0.5 * sin(2 * Double.pi * tremoloHz * t)))
            }
        }
        return out
    }

    /// Frequency (Hz) of MIDI note `midi` (69 = A 440 Hz).
    static func midiHz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

    /// Held chords in sequence: each a list of MIDI notes lasting chordSec; `harmonics` harmonics of 1/h, fundamental
    /// amp / number of notes; 10 ms attack and release per chord.
    static func chordSequence(_ chords: [[Double]], _ chordSec: Double, _ sampleRate: Double, harmonics: Int = 4,
                              amp: Double = 0.3) -> [Float] {
        let per = Int(JSMath.round(chordSec * sampleRate))
        let ramp = Int(JSMath.round(0.01 * sampleRate))
        var out = [Float](repeating: 0, count: per * chords.count)
        out.withUnsafeMutableBufferPointer { o in
            for (c, notes) in chords.enumerated() {
                let gain = amp / Double(notes.count)
                let freqs = notes.map { midiHz($0) }
                for i in 0..<per {
                    let t = Double(i) / sampleRate
                    var v = 0.0
                    for f in freqs {
                        var h = 1
                        while h <= harmonics {
                            v += sin(2 * Double.pi * f * Double(h) * t) / Double(h)
                            h += 1
                        }
                    }
                    let env = min(1, Double(i) / Double(ramp), Double(per - 1 - i) / Double(ramp))
                    o[c * per + i] = Float(gain * env * v)
                }
            }
        }
        return out
    }

    /// A section of songWithSections: bars and instruments (gains; 0 = absent).
    struct SongSection {
        var bars: Int
        var kick: Double
        var hat: Double
        var chord: Double
        var vocal: Double
    }

    /// intro (hi-hat only), verse, chorus (loud chord), outro (soft kick and chord).
    static let songSections: [SongSection] = [
        SongSection(bars: 16, kick: 0, hat: 1, chord: 0, vocal: 0),
        SongSection(bars: 32, kick: 1, hat: 1, chord: 0, vocal: 2),
        SongSection(bars: 32, kick: 1, hat: 1, chord: 1.5, vocal: 2),
        SongSection(bars: 16, kick: 0.6, hat: 0, chord: 0.3, vocal: 0),
    ]
    static let songBpm = 120.0
    static let songOffsetSec = 0.1

    /// Song with sections at 120 BPM in 4/4, first downbeat at songOffsetSec, a bar every 2 s. `pickupBeats`: upbeats
    /// before the first downbeat (weak kicks and hi-hat of the first section).
    static func songWithSections(_ sampleRate: Double, _ plan: [SongSection] = songSections, pickupBeats: Int = 0) -> [Float] {
        let barSec = (4 * 60) / songBpm
        let beatSec = 60 / songBpm
        let totalBars = plan.reduce(0) { $0 + $1.bars }
        let pickupSec = Double(pickupBeats) * beatSec
        var out = [Float](repeating: 0, count: Int(JSMath.round((songOffsetSec + pickupSec + Double(totalBars) * barSec) * sampleRate)))
        let kick = kickSound(sampleRate)
        let hat = hatSound(sampleRate)
        let progression: [[Double]] = [[57, 60, 64], [53, 57, 60], [55, 60, 64], [55, 59, 62]]
        if pickupBeats > 0 && !plan.isEmpty {
            let pickup = beatTimes(songBpm, songOffsetSec, songOffsetSec + pickupSec - 1e-6)
            if plan[0].kick > 0 { addHits(&out, sampleRate, pickup, kick, 0.7 * plan[0].kick) }
            if plan[0].hat > 0 { addHits(&out, sampleRate, pickup, hat, plan[0].hat) }
        }
        var fromSec = songOffsetSec + pickupSec
        for (index, section) in plan.enumerated() {
            let toSec = fromSec + Double(section.bars) * barSec
            let beats = beatTimes(songBpm, fromSec, toSec - 1e-6)
            if section.kick > 0 {
                addHits(&out, sampleRate, beats.enumerated().filter { $0.offset % 4 == 0 }.map(\.element), kick, section.kick)
                addHits(&out, sampleRate, beats.enumerated().filter { $0.offset % 4 != 0 }.map(\.element), kick, 0.7 * section.kick)
            }
            if section.hat > 0 { addHits(&out, sampleRate, beats, hat, section.hat) }
            let start = Int(JSMath.round(fromSec * sampleRate))
            func mix(_ part: [Float]) {
                var i = 0
                while i < part.count && start + i < out.count {
                    out[start + i] = Float(Double(out[start + i]) + Double(part[i]))
                    i += 1
                }
            }
            if section.chord > 0 {
                let chords = (0..<section.bars).map { progression[$0 % progression.count] }
                mix(chordSequence(chords, barSec, sampleRate, harmonics: 4, amp: 0.35 * section.chord))
            }
            if section.vocal > 0 {
                var voice = vocalLike(Int(JSMath.round(Double(section.bars) * barSec * sampleRate)), sampleRate, 220,
                                      seed: UInt32(11 + index))
                for i in voice.indices { voice[i] = Float(Double(voice[i]) * section.vocal) }
                mix(voice)
            }
            fromSec = toSec
        }
        return out
    }

    /// Moves each instant by a Gaussian value (deviation sigmaSec), clamped to ±maxSec.
    static func jitter(_ times: [Double], _ sigmaSec: Double, _ maxSec: Double, seed: UInt32 = 4) -> [Double] {
        let rand = seededRandom(seed)
        return times.map { t in
            // Box-Muller
            let u = max(1e-12, rand())
            let g = (-2 * log(u)).squareRoot() * cos(2 * Double.pi * rand())
            return t + max(-maxSec, min(maxSec, g * sigmaSec))
        }
    }

    /// Random instants (Poisson process) with ratePerSec events per second in [0, sec).
    static func poissonTimes(_ ratePerSec: Double, _ sec: Double, seed: UInt32 = 5) -> [Double] {
        let rand = seededRandom(seed)
        var times: [Double] = []
        var t = -log(1 - rand()) / ratePerSec
        while t < sec {
            times.append(t)
            t += -log(1 - rand()) / ratePerSec
        }
        return times
    }
}
