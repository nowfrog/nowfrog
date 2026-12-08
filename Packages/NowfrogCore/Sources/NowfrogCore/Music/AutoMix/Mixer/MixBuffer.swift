import Foundation

/// A decoded track for the mixer (SF `AudioBuffer`): interleaved 16-bit PCM at the mixer's sample rate, read at random
/// by the render thread. Samples are stored at half scale (`sampleScale` = 2/32768), so decoded overs up to +6 dBFS
/// survive until the gains bring them down, as in SF's float buffers. The memory is owned by `owner` (a memory-mapped
/// file in the App, an allocation in tests and for reversed segments).
public final class MixBuffer: @unchecked Sendable {
    /// Int16 → float: ±32768 is ±2.0.
    public static let sampleScale: Float = 2 / 32768

    public let frames: Int
    /// 1 or 2.
    public let channels: Int
    public let sampleRate: Double
    let samples: UnsafePointer<Int16>
    private let owner: AnyObject?
    private let allocated: UnsafeMutablePointer<Int16>?

    /// Samples owned elsewhere: `owner` keeps them alive for the buffer's lifetime.
    public init(frames: Int, channels: Int, sampleRate: Double, samples: UnsafePointer<Int16>, owner: AnyObject) {
        self.frames = max(0, frames)
        self.channels = channels >= 2 ? 2 : 1
        self.sampleRate = sampleRate
        self.samples = samples
        self.owner = owner
        allocated = nil
    }

    /// Copies float channels (one or two, the same length) into a new buffer.
    public init(left: [Float], right: [Float]? = nil, sampleRate: Double) {
        let n = left.count
        let ch = right == nil ? 1 : 2
        let p = UnsafeMutablePointer<Int16>.allocate(capacity: max(1, n * ch))
        for i in 0..<n {
            p[i * ch] = Self.quantize(left[i])
            if let right { p[i * ch + 1] = Self.quantize(i < right.count ? right[i] : 0) }
        }
        frames = n
        channels = ch
        self.sampleRate = sampleRate
        samples = UnsafePointer(p)
        owner = nil
        allocated = p
    }

    deinit { allocated?.deallocate() }

    /// Float → stored Int16 (half scale, clipped at ±2.0).
    public static func quantize(_ x: Float) -> Int16 {
        let v = (x / sampleScale).rounded()
        return Int16(max(-32768, min(32767, v.isFinite ? v : 0)))
    }

    public var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }

    /// Sample of channel `ch` (0 or 1; a mono buffer gives the same to both) at `frame`; 0 outside the buffer.
    @inline(__always)
    func sample(_ frame: Int, _ ch: Int) -> Float {
        guard frame >= 0 && frame < frames else { return 0 }
        return Float(samples[frame * channels + (channels == 2 ? ch : 0)]) * Self.sampleScale
    }

    /// Linear interpolation at a fractional frame (Web Audio's AudioBufferSourceNode).
    @inline(__always)
    func sample(at pos: Double, _ ch: Int) -> Float {
        let i = Int(pos.rounded(.down))
        let f = Float(pos - Double(i))
        let a = sample(i, ch)
        if f == 0 { return a }
        return a + (sample(i + 1, ch) - a) * f
    }

    /// Copies `count` frames from `start` into `left` and `right` (a mono buffer gives the same to both).
    public func copy(from start: Int, count: Int, left: inout [Float], right: inout [Float]) {
        for i in 0..<count {
            left[i] = sample(start + i, 0)
            right[i] = sample(start + i, 1)
        }
    }

    /// The `fromSec ..< fromSec + lenSec` piece played backwards, as a new buffer (SF reversedSegment: backspin).
    public func reversedSegment(fromSec: Double, lenSec: Double) -> MixBuffer {
        let start = max(0, Int((fromSec * sampleRate).rounded(.down)))
        let n = max(1, min(frames - start, Int((lenSec * sampleRate).rounded())))
        var l = [Float](repeating: 0, count: n)
        var r = channels == 2 ? [Float](repeating: 0, count: n) : nil
        for i in 0..<n {
            l[n - 1 - i] = sample(start + i, 0)
            r?[n - 1 - i] = sample(start + i, 1)
        }
        return MixBuffer(left: l, right: r, sampleRate: sampleRate)
    }
}
