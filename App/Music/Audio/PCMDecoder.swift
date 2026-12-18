import AVFoundation
import Darwin
import NowfrogCore

/// Decodes a whole audio file for the mixer (SF decodeAudioData): resampled to the mixer rate when needed, stored as
/// half-scale 16-bit PCM (MixBuffer's format) in a temporary file that is memory-mapped and unlinked at once. The
/// mapping lives as long as the MixBuffer; nothing stays on disk, even after a crash.
enum PCMDecoder {
    struct DecodeError: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Owns a read-only mapping.
    private final class Mapping {
        let base: UnsafeMutableRawPointer
        let length: Int
        init(base: UnsafeMutableRawPointer, length: Int) { self.base = base; self.length = length }
        deinit { munmap(base, length) }
    }

    nonisolated static func decode(_ url: URL, sampleRate: Double) async throws -> MixBuffer {
        try await Task.detached(priority: .userInitiated) { try decodeNow(url, sampleRate: sampleRate) }.value
    }

    private nonisolated static func decodeNow(_ url: URL, sampleRate: Double) throws -> MixBuffer {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        let channels = AVAudioChannelCount(min(2, max(1, Int(inFormat.channelCount))))
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels,
                                            interleaved: false) else { throw DecodeError(message: "no output format") }
        let block: AVAudioFrameCount = 32_768
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: block) else {
            throw DecodeError(message: "no input buffer")
        }
        let direct = inFormat.sampleRate == sampleRate && inFormat.channelCount == channels
            && inFormat.commonFormat == .pcmFormatFloat32 && !inFormat.isInterleaved
        let converter = direct ? nil : AVAudioConverter(from: inFormat, to: outFormat)
        if !direct && converter == nil { throw DecodeError(message: "no converter") }
        let outCapacity = AVAudioFrameCount(Double(block) * sampleRate / inFormat.sampleRate) + 1024
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else {
            throw DecodeError(message: "no output buffer")
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("now-pcm-\(UUID().uuidString).raw")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let handle = try FileHandle(forWritingTo: tmp)
        var frames = 0
        var scratch = [Int16]()

        func write(_ b: AVAudioPCMBuffer) throws {
            let n = Int(b.frameLength)
            guard n > 0, let data = b.floatChannelData else { return }
            let ch = Int(channels)
            if scratch.count < n * ch { scratch = [Int16](repeating: 0, count: n * ch) }
            scratch.withUnsafeMutableBufferPointer { out in
                MixBuffer.quantize((0..<ch).map { UnsafePointer(data[$0]) }, count: n, to: out.baseAddress!)
            }
            try scratch.withUnsafeBytes { raw in
                try handle.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!),
                                                  count: n * ch * 2, deallocator: .none))
            }
            frames += n
        }

        do {
            if let converter {
                var finished = false
                while !finished {
                    var readError: Error?
                    var status = AVAudioConverterOutputStatus.haveData
                    var convertError: NSError?
                    outBuf.frameLength = 0
                    status = converter.convert(to: outBuf, error: &convertError) { _, inputStatus in
                        if file.framePosition >= file.length {
                            inputStatus.pointee = .endOfStream
                            return nil
                        }
                        do {
                            try file.read(into: inBuf, frameCount: block)
                        } catch {
                            readError = error
                            inputStatus.pointee = .endOfStream
                            return nil
                        }
                        inputStatus.pointee = inBuf.frameLength > 0 ? .haveData : .endOfStream
                        return inBuf
                    }
                    if let readError { throw readError }
                    if status == .error { throw convertError ?? DecodeError(message: "conversion failed") }
                    try write(outBuf)
                    if status == .endOfStream || (status == .inputRanDry && outBuf.frameLength == 0) { finished = true }
                }
            } else {
                while file.framePosition < file.length {
                    try file.read(into: inBuf, frameCount: block)
                    if inBuf.frameLength == 0 { break }
                    try write(inBuf)
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard frames > 0 else { throw DecodeError(message: "empty audio") }

        let length = frames * Int(channels) * 2
        let fd = open(tmp.path, O_RDONLY)
        guard fd >= 0 else { throw DecodeError(message: "cannot open the decoded audio") }
        defer { close(fd) }
        guard let base = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), base != MAP_FAILED else {
            throw DecodeError(message: "cannot map the decoded audio")
        }
        let mapping = Mapping(base: base, length: length)
        return MixBuffer(frames: frames, channels: Int(channels), sampleRate: sampleRate,
                         samples: UnsafePointer(base.assumingMemoryBound(to: Int16.self)), owner: mapping)
    }
}
