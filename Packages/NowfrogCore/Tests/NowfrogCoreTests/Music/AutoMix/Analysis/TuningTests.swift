import XCTest
@testable import NowfrogCore

/// Minimal WAV reader for the tuning report (SF tuning.test.ts `readWav`): PCM 16/24 bit and float 32, mono or stereo
/// (beyond two channels the first two are kept).
enum TestWav {
    struct WavData {
        var sampleRate: Double
        var left: [Float]
        var right: [Float]?
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func readWav(_ bytes: [UInt8]) throws -> WavData {
        func tag(_ at: Int) -> String { String(decoding: bytes[at..<(at + 4)], as: UTF8.self) }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        if bytes.count < 12 || tag(0) != "RIFF" || tag(8) != "WAVE" { throw Failure(description: "WAV: missing RIFF/WAVE header") }
        var format = 0, channels = 0, sampleRate = 0, bits = 0
        var dataAt = -1, dataLen = 0
        var pos = 12
        while pos + 8 <= bytes.count {
            let id = tag(pos)
            let size = u32(pos + 4)
            let body = pos + 8
            if id == "fmt " {
                format = u16(body)
                channels = u16(body + 2)
                sampleRate = u32(body + 4)
                bits = u16(body + 14)
                // WAVE_FORMAT_EXTENSIBLE: the real format is in the first two bytes of the subformat
                if format == 0xfffe && size >= 26 { format = u16(body + 24) }
            } else if id == "data" {
                dataAt = body
                dataLen = min(size, bytes.count - body) // size 0 or too large (file being written): up to the end
                break
            }
            pos = body + size + (size & 1) // chunks are 2-byte aligned
        }
        if sampleRate <= 0 || dataAt < 0 { throw Failure(description: "WAV: missing fmt or data chunk") }
        if channels < 1 { throw Failure(description: "WAV: invalid channels") }
        let bytesPer = bits >> 3
        let supported = (format == 1 && (bits == 16 || bits == 24)) || (format == 3 && bits == 32)
        if !supported { throw Failure(description: "WAV: unsupported format (format \(format), \(bits) bit)") }
        let frames = dataLen / (bytesPer * channels)
        let stride = bytesPer * channels
        func channel(_ c: Int) -> [Float] {
            var out = [Float](repeating: 0, count: frames)
            var at = dataAt + c * bytesPer
            for i in 0..<frames {
                if format == 3 {
                    out[i] = Float(bitPattern: UInt32(u32(at)))
                } else if bits == 16 {
                    out[i] = Float(Double(Int16(bitPattern: UInt16(u16(at)))) / 32768)
                } else {
                    let v = Int32(bytes[at]) | Int32(bytes[at + 1]) << 8 | Int32(bytes[at + 2]) << 16
                    out[i] = Float(Double((v << 8) >> 8) / 8388608) // 24-bit sign extension
                }
                at += stride
            }
            return out
        }
        return WavData(sampleRate: Double(sampleRate), left: channel(0), right: channels == 1 ? nil : channel(1))
    }
}

// SF src/core/automix/tuning.test.ts (3 cases). The report needs AUTOMIX_WAV_DIR (skipped without it); it prints the
// analyses only: the pair candidates come from the planner (mixPlan), which is not part of this module.
final class TuningTests: XCTestCase {
    private func header(_ dataBytes: Int, _ sampleRate: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 44 + dataBytes)
        func put(_ at: Int, _ s: String) { for (i, c) in s.utf8.enumerated() { b[at + i] = c } }
        func u16(_ at: Int, _ v: Int) { b[at] = UInt8(v & 0xff); b[at + 1] = UInt8((v >> 8) & 0xff) }
        func u32(_ at: Int, _ v: Int) { u16(at, v & 0xffff); u16(at + 2, (v >> 16) & 0xffff) }
        put(0, "RIFF")
        u32(4, 36 + dataBytes)
        put(8, "WAVE")
        put(12, "fmt ")
        u32(16, 16)
        u16(20, 1) // PCM
        u16(22, 2) // stereo
        u32(24, sampleRate)
        u32(28, sampleRate * 4)
        u16(32, 4)
        u16(34, 16)
        put(36, "data")
        u32(40, dataBytes)
        return b
    }

    func testReadsA16BitStereoPcmRateAndSamples() throws {
        var b = header(8, 44100)
        for (i, s) in [16384, -16384, 32767, -32768].enumerated() {
            let u = UInt16(bitPattern: Int16(s))
            b[44 + i * 2] = UInt8(u & 0xff)
            b[44 + i * 2 + 1] = UInt8(u >> 8)
        }
        let wav = try TestWav.readWav(b)
        XCTAssertEqual(wav.sampleRate, 44100)
        let right = try XCTUnwrap(wav.right)
        XCTAssertEqual(wav.left.count, 2)
        XCTAssertEqual(Double(wav.left[0]), 0.5, accuracy: 0.5e-4)
        XCTAssertEqual(Double(right[0]), -0.5, accuracy: 0.5e-4)
        XCTAssertEqual(Double(wav.left[1]), 32767.0 / 32768, accuracy: 0.5e-4)
        XCTAssertEqual(right[1], -1)
    }

    func testThrowsIfTheHeaderIsNotRiff() {
        var b = header(8, 44100)
        b[0] = UInt8(ascii: "X")
        XCTAssertThrowsError(try TestWav.readWav(b))
    }

    private static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    func testReportOnLocalWavs() throws {
        guard let dir = ProcessInfo.processInfo.environment["AUTOMIX_WAV_DIR"], !dir.isEmpty else {
            throw XCTSkip("AUTOMIX_WAV_DIR not set")
        }
        let url = URL(fileURLWithPath: dir)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir)
            .filter { $0.lowercased().hasSuffix(".wav") }
            .sorted()
        var lines: [String] = []
        for name in files {
            let wav = try TestWav.readWav([UInt8](try Data(contentsOf: url.appendingPathComponent(name))))
            let len = Double(wav.left.count) / wav.sampleRate
            let t0 = Date()
            let analyzer = try AutoMixAnalysis.createAnalyzer(sampleRate: wav.sampleRate, durationSec: len)
            try analyzer.push(wav.left, wav.right)
            let a = try analyzer.finish()
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            guard let s = a.structure, hasStructure(a) else { throw TestWav.Failure(description: "\(name): no structure") }
            lines.append("\n== \(name) (\(String(format: "%.1f", len)) s, analysis \(ms) ms, debug build)")
            lines.append("bpm \(s.bpm.map { String(format: "%.1f", $0) } ?? "-"), gridConfidence \(String(format: "%.2f", s.gridConfidence))")
            if let k = s.key {
                let c = AutoMixKey.camelotOf(tonic: k.tonic, mode: k.mode)
                lines.append("key \(Self.noteNames[k.tonic]) \(k.mode.rawValue), Camelot \(c.number)\(c.letter)")
            } else {
                lines.append("key -")
            }
            lines.append("sections " + s.sections.map { x in
                "\(String(format: "%.1f", x.startBar < s.bars.count ? s.bars[x.startBar] : 0))s \(x.label.rawValue)/\(x.energy.rawValue)"
            }.joined(separator: ", "))
        }
        print(lines.joined(separator: "\n"))
        XCTAssertGreaterThan(files.count, 0)
    }
}
