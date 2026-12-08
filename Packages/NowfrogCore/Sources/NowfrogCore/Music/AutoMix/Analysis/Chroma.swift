import Foundation

// Chromagram for AutoMix (analysis v3, SF src/core/automix/chroma.ts): how much energy falls on each of the 12 pitch
// classes (C, C#, ... B), one frame every chromaHopSec over the whole track. Feeds the key (AutoMixKey) and the
// sections (bar chroma, AutoMixStructure).
// Streaming: takes the reduced mono signal (~11 kHz) in chunks from the beat analyzer (onReduced, reused buffer: only
// what is needed is copied) and keeps only the last FFT window and 13 numbers per frame.
//
// push: 4th-order Butterworth low-pass at chromaLpHz (two biquads), then one sample every chromaDecimate (~2.8 kHz)
// into a ring of chromaFft samples. When the ring covers frame k (centred at (k + 0.5) × chromaHopSec, Hann, zeros
// before the start) the FFT runs. FFT: real chromaFft points as a complex FFT of half the size (even and odd samples),
// radix 2 in place on Double arrays, ported line by line. Only whole octaves inside [chromaMinHz, chromaMaxHz] are used
// (4 per class, E2...D#6); every bin gives its power (corrected for the low-pass) to the nearest note and every note
// its amplitude (square root of the power) to its class.
// finish: the frames whose centre falls in the track but run past its end (zeros after the end).

public enum AutoMixChroma {
    /// Low-pass (Hz) before decimation.
    public static let chromaLpHz: Double = 1400
    /// One sample every chromaDecimate of the reduced signal (~11 kHz → ~2.8 kHz).
    public static let chromaDecimate = 4
    /// FFT points (Hann window): at ~2.8 kHz about 0.74 s, a bin every ~1.35 Hz.
    public static let chromaFft = 2048
    /// Hop (s) between two chroma frames.
    public static let chromaHopSec = 0.5
    /// Band considered (Hz).
    public static let chromaMinHz: Double = 65
    public static let chromaMaxHz: Double = 1300

    /// Below this energy a frame is silent (zeros).
    private static let silentEnergy = 1e-9

    public struct ChromaFrames: Sendable, Equatable {
        /// Hop (s) between frames: frame k is centred at (k + 0.5) × hopSec.
        public var hopSec: Double
        public var frames: Int
        /// 12 values per frame (data[k * 12 + class], class 0 = C), sum 1; zeros for a silent frame.
        public var data: [Float]
        /// Energy of the frame: sum of the amplitudes of the notes considered (arbitrary units).
        public var energy: [Float]
    }

    private struct Biquad {
        var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    }

    /// Normalized coefficients of an RBJ low-pass biquad at hz, quality q.
    private static func lowPass(_ hz: Double, _ q: Double, _ rate: Double) -> Biquad {
        let w = (2 * Double.pi * hz) / rate
        let c = cos(w)
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha
        return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0, a1: (-2 * c) / a0, a2: (1 - alpha) / a0)
    }

    /// Power gain |H|² of biquad f at hz.
    private static func powerGain(_ f: Biquad, _ hz: Double, _ rate: Double) -> Double {
        let w = (2 * Double.pi * hz) / rate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = f.b0 + f.b1 * c1 + f.b2 * c2, ni = -(f.b1 * s1 + f.b2 * s2)
        let dr = 1 + f.a1 * c1 + f.a2 * c2, di = -(f.a1 * s1 + f.a2 * s2)
        return (nr * nr + ni * ni) / (dr * dr + di * di)
    }

    static func createChromaAnalyzer(reducedRate: Double) throws -> ChromaAnalyzer {
        try ChromaAnalyzer(reducedRate: reducedRate)
    }

    /// SF `ChromaAnalyzer`.
    final class ChromaAnalyzer {
        private let n = AutoMixChroma.chromaFft
        private let mHalf = AutoMixChroma.chromaFft / 2
        private let mask = AutoMixChroma.chromaFft - 1
        private let rate: Double
        private let hopSamples: Double
        private let f1: Biquad
        private let f2: Biquad
        private let rev: [Int]
        private let cosT: [Double]
        private let sinT: [Double]
        private let win: [Double]
        private let notes: Int
        private let kMin: Int
        private let bins: Int
        private let noteOfBin: [Int]
        private let binGain: [Double]
        private let postCos: [Double]
        private let postSin: [Double]
        private let classOfNote: [Int]

        private var re: [Double]
        private var im: [Double]
        private var classes = [Double](repeating: 0, count: 12)
        private var notePower: [Double]
        private var ring: [Double]
        private var data = AutoMixGrowable()
        private var energy = AutoMixGrowable()

        private var s11 = 0.0, s12 = 0.0, s21 = 0.0, s22 = 0.0
        private var phase = 0
        private var count = 0
        private var frame = 0
        private var readyAt = 0
        private var result: ChromaFrames?

        init(reducedRate: Double) throws {
            if !reducedRate.isFinite || reducedRate <= 0 { throw AutoMixAnalysisError("invalid rate: \(reducedRate)") }
            let N = AutoMixChroma.chromaFft
            let M = N / 2
            rate = reducedRate / Double(AutoMixChroma.chromaDecimate)
            hopSamples = AutoMixChroma.chromaHopSec * rate
            // 4th-order Butterworth: two biquads with Q 0.5412 and 1.3066
            f1 = AutoMixChroma.lowPass(AutoMixChroma.chromaLpHz, 0.5411961, reducedRate)
            f2 = AutoMixChroma.lowPass(AutoMixChroma.chromaLpHz, 1.3065630, reducedRate)

            var bits = 0
            while 1 << bits < M { bits += 1 }
            var rev = [Int](repeating: 0, count: M)
            for i in 0..<M {
                var r = 0
                for b in 0..<bits { r |= ((i >> b) & 1) << (bits - 1 - b) }
                rev[i] = r
            }
            self.rev = rev
            var cosT = [Double](repeating: 0, count: M / 2)
            var sinT = [Double](repeating: 0, count: M / 2)
            for i in 0..<(M / 2) {
                cosT[i] = cos((2 * Double.pi * Double(i)) / Double(M))
                sinT[i] = sin((2 * Double.pi * Double(i)) / Double(M))
            }
            self.cosT = cosT
            self.sinT = sinT
            var win = [Double](repeating: 0, count: N)
            for i in 0..<N { win[i] = 0.5 - 0.5 * cos((2 * Double.pi * Double(i)) / Double(N)) }
            self.win = win

            let midiOfHz = { (hz: Double) in 69 + 12 * log2(hz / 440) }
            let topNote = Int((midiOfHz(AutoMixChroma.chromaMaxHz) - 0.5).rounded(.down))
            let lowestAllowed = Int((midiOfHz(AutoMixChroma.chromaMinHz) + 0.5).rounded(.up))
            let notes = 12 * Int((Double(topNote - lowestAllowed + 1) / 12).rounded(.down))
            let lowNote = topNote - notes + 1
            let rate = self.rate
            let binOfMidi = { (midi: Double) in (440 * pow(2, (midi - 69) / 12) * Double(N)) / rate }
            let kMin = max(1, Int(binOfMidi(Double(lowNote) - 0.5).rounded(.up)))
            let kMax = min(M - 1, Int(binOfMidi(Double(topNote) + 0.5).rounded(.down)))
            let bins = max(0, kMax - kMin + 1)
            var noteOfBin = [Int](repeating: 0, count: bins)
            var binGain = [Double](repeating: 0, count: bins)
            var postCos = [Double](repeating: 0, count: bins)
            var postSin = [Double](repeating: 0, count: bins)
            for j in 0..<bins {
                let k = kMin + j
                let hz = (Double(k) * rate) / Double(N)
                let note = Int(JSMath.round(midiOfHz(hz)))
                noteOfBin[j] = min(notes - 1, max(0, note - lowNote))
                binGain[j] = 1 / (AutoMixChroma.powerGain(f1, hz, reducedRate) * AutoMixChroma.powerGain(f2, hz, reducedRate))
                postCos[j] = cos((2 * Double.pi * Double(k)) / Double(N))
                postSin[j] = sin((2 * Double.pi * Double(k)) / Double(N))
            }
            self.notes = notes
            self.kMin = kMin
            self.bins = bins
            self.noteOfBin = noteOfBin
            self.binGain = binGain
            self.postCos = postCos
            self.postSin = postSin
            classOfNote = (0..<notes).map { (lowNote + $0) % 12 }

            re = [Double](repeating: 0, count: M)
            im = [Double](repeating: 0, count: M)
            notePower = [Double](repeating: 0, count: notes)
            ring = [Double](repeating: 0, count: N)
            readyAt = centerOf(0) + M
        }

        /// Decimated sample at the centre of frame k.
        private func centerOf(_ k: Int) -> Int { Int(JSMath.round((Double(k) + 0.5) * hopSamples)) }

        /// FFT of the window centred on `center` (samples outside [0, count) count zero) and its 12 classes.
        private func computeFrame(_ center: Int) {
            let M = mHalf, mask = self.mask, count = self.count
            let start = center - M
            let rev = self.rev, win = self.win, cosT = self.cosT, sinT = self.sinT
            ring.withUnsafeBufferPointer { ring in
            re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                // even samples in the real part, odd in the imaginary one, already in bit-reversed order
                if start >= 0 && start + n <= count {
                    for k in 0..<M {
                        let i = start + 2 * k
                        let r = rev[k]
                        re[r] = ring[i & mask] * win[2 * k]
                        im[r] = ring[(i + 1) & mask] * win[2 * k + 1]
                    }
                } else {
                    for k in 0..<M {
                        let i = start + 2 * k
                        let r = rev[k]
                        re[r] = i >= 0 && i < count ? ring[i & mask] * win[2 * k] : 0
                        im[r] = i + 1 >= 0 && i + 1 < count ? ring[(i + 1) & mask] * win[2 * k + 1] : 0
                    }
                }
                var size = 2
                while size <= M {
                    let half = size >> 1
                    let step = M / size
                    for j in 0..<half {
                        let wr = cosT[j * step]
                        let wi = -sinT[j * step]
                        var a = j
                        while a < M {
                            let b = a + half
                            let xr = re[b], xi = im[b]
                            let tr = wr * xr - wi * xi
                            let ti = wr * xi + wi * xr
                            re[b] = re[a] - tr
                            im[b] = im[a] - ti
                            re[a] += tr
                            im[a] += ti
                            a += size
                        }
                    }
                    size *= 2
                }
            }
            }
            }
            // real spectrum (up to a factor 2): X[k] = E + W^k O from Z[k] and Z[M - k]; power per note, then its
            // amplitude to the class
            for j in notePower.indices { notePower[j] = 0 }
            for j in 0..<bins {
                let k = kMin + j
                let a = re[k], b = im[k], c = re[M - k], d = im[M - k]
                let er = a + c, ei = b - d, or = b + d, oi = c - a
                let cs = postCos[j], sn = postSin[j]
                let xr = er + or * cs + oi * sn
                let xi = ei + oi * cs - or * sn
                notePower[noteOfBin[j]] += (xr * xr + xi * xi) * binGain[j]
            }
            for p in 0..<12 { classes[p] = 0 }
            var total = 0.0
            for n in 0..<notes {
                let amp = notePower[n].squareRoot()
                classes[classOfNote[n]] += amp
                total += amp
            }
            let silent = !(total > AutoMixChroma.silentEnergy)
            for p in 0..<12 { data.push(silent ? 0 : classes[p] / total) }
            energy.push(silent ? 0 : total)
        }

        func push(_ chunk: [Float]) throws {
            try chunk.withUnsafeBufferPointer { try push($0) }
        }

        /// A chunk of the reduced signal (not kept: the caller may reuse it).
        func push(_ chunk: UnsafeBufferPointer<Float>) throws {
            if result != nil { throw AutoMixAnalysisError("analysis already closed") }
            let b10 = f1.b0, b11 = f1.b1, b12 = f1.b2, a11 = f1.a1, a12 = f1.a2
            let b20 = f2.b0, b21 = f2.b1, b22 = f2.b2, a21 = f2.a1, a22 = f2.a2
            let d = AutoMixChroma.chromaDecimate, m = mask, M = mHalf
            var x1 = s11, x2 = s12, y1 = s21, y2 = s22
            var ph = phase, n = count, ready = readyAt
            for i in 0..<chunk.count {
                let x = Double(chunk[i])
                // transposed direct form II, two sections
                let u = b10 * x + x1
                x1 = b11 * x - a11 * u + x2
                x2 = b12 * x - a12 * u
                let y = b20 * u + y1
                y1 = b21 * u - a21 * y + y2
                y2 = b22 * u - a22 * y
                ph += 1
                if ph == d {
                    ph = 0
                    ring[n & m] = y
                    n += 1
                    if n == ready {
                        count = n
                        computeFrame(ready - M)
                        frame += 1
                        ready = centerOf(frame) + M
                    }
                }
            }
            s11 = x1
            s12 = x2
            s21 = y1
            s22 = y2
            phase = ph
            count = n
            readyAt = ready
        }

        /// Closes the analysis (once; later calls give the same result).
        func finish() -> ChromaFrames {
            if let result { return result }
            var center = centerOf(frame)
            while center < count {
                computeFrame(center)
                frame += 1
                center = centerOf(frame)
            }
            let r = ChromaFrames(hopSec: AutoMixChroma.chromaHopSec, frames: frame, data: data.view().map { Float($0) },
                                 energy: energy.view().map { Float($0) })
            result = r
            return r
        }
    }

    /// Mean chroma of the frames centred in [fromSec, toSec), weighted by energy: 12 values summing to 1, zeros without
    /// frames or when all are silent.
    static func chromaOver(_ c: ChromaFrames, _ fromSec: Double, _ toSec: Double) -> [Double] {
        var out = [Double](repeating: 0, count: 12)
        let first = max(0, Int((fromSec / c.hopSec - 0.5).rounded(.up)))
        let end = min(c.frames, Int((toSec / c.hopSec - 0.5).rounded(.up)))
        var total = 0.0
        var k = first
        while k < end {
            let e = Double(c.energy[k])
            if e > 0 {
                for p in 0..<12 { out[p] += e * Double(c.data[k * 12 + p]) }
                total += e
            }
            k += 1
        }
        if total > 0 { for p in 0..<12 { out[p] /= total } }
        return out
    }
}
