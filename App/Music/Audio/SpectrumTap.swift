import Accelerate
import AVFoundation
import NowfrogCore

/// Spectrum of the final mix (SF's AnalyserNode after `output`, dossier §8.5): a tap on the main mixer fills a ring of
/// mono samples stamped with their host time; each read takes the 256 samples being heard now and turns them into the
/// 128 bytes of `getByteFrequencyData` (Blackman window, vDSP FFT 256, smoothing 0.5, −80…−10 dB).
///
/// iOS delivers tap blocks of about 100 ms whatever size is asked, so the newest sample is often older than "now":
/// the read window trails the heard position by one delivered block, which keeps it moving smoothly every frame
/// (the bars lag the sound by at most that block).
final class SpectrumTap: @unchecked Sendable {
    private static let ringSize = 1 << 15
    /// No new samples for this long: nothing sounds (readSpectrum returns false).
    private static let staleSec = 0.5

    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: SpectrumTap.ringSize)
    /// Samples written so far (the newest is at index written - 1).
    private var written = 0
    /// Host time (s) at which the newest sample is heard (start of its block + block length).
    private var newestAt = 0.0
    private var sampleRate = 48_000.0
    private var lastBlock = 0

    // main actor only
    private var analyser = SpectrumAnalyser()
    private var window = [Float](repeating: 0, count: SpectrumAnalyser.fftSize)
    private let setup = vDSP_create_fftsetup(8, FFTRadix(kFFTRadix2))
    private weak var node: AVAudioNode?

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    /// Starts or stops reading the mix of `node` (the main mixer).
    @MainActor
    func setEnabled(_ on: Bool, node mixer: AVAudioNode) {
        if on {
            guard node == nil else { return }
            node = mixer
            reset()
            mixer.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tapBlock(self))
        } else {
            node?.removeTap(onBus: 0)
            node = nil
            reset()
        }
    }

    private func reset() {
        lock.lock()
        written = 0
        newestAt = 0
        lastBlock = 0
        lock.unlock()
        analyser.reset()
    }

    /// The tap block runs on an audio thread: formed outside the main actor (Swift 6 executor check).
    private nonisolated static func tapBlock(_ tap: SpectrumTap) -> AVAudioNodeTapBlock {
        { buffer, when in tap.append(buffer, when) }
    }

    private nonisolated func append(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return }
        let rate = buffer.format.sampleRate
        let start = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime)
                                         : AVAudioTime.seconds(forHostTime: mach_absolute_time()) - Double(frames) / rate
        lock.lock()
        defer { lock.unlock() }
        let mask = Self.ringSize - 1
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels { sum += data[c][i] }
            ring[(written + i) & mask] = sum / Float(channels)
        }
        written += frames
        sampleRate = rate
        lastBlock = frames
        newestAt = start + Double(frames) / rate
    }

    /// Fills `out` with the 128 bins of the mix heard now; false (untouched) if nothing new sounds.
    @MainActor
    func read(_ out: inout [UInt8]) -> Bool {
        guard node != nil else { return false }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let n = SpectrumAnalyser.fftSize
        lock.lock()
        let fresh = written >= n && now - newestAt < Self.staleSec + Double(lastBlock) / sampleRate
        if fresh {
            // the sample heard now, one delivered block back so that the window is always inside the ring
            let heard = written + Int(((now - newestAt) * sampleRate).rounded(.down)) - lastBlock
            let end = max(n, min(written, heard))
            let mask = Self.ringSize - 1
            for i in 0..<n { window[i] = ring[(end - n + i) & mask] }
        }
        lock.unlock()
        guard fresh, let setup else { return false }
        out = analyser.byteFrequencyData(window) { Self.magnitudes(setup, $0) }
        return true
    }

    /// Unscaled |X[k]|, k = 0..<128, of 256 real samples with vDSP (zrip output is twice the DFT).
    private static func magnitudes(_ setup: FFTSetup, _ x: [Float]) -> [Double] {
        let half = x.count / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBufferPointer { xp in
                    xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Double(x.count))), FFTDirection(FFT_FORWARD))
            }
        }
        var out = [Double](repeating: 0, count: half)
        out[0] = Double(abs(real[0])) / 2   // imag[0] holds Nyquist, not a bin we read
        for k in 1..<half { out[k] = Double((real[k] * real[k] + imag[k] * imag[k]).squareRoot()) / 2 }
        return out
    }
}
