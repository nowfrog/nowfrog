import Compression
import Foundation

/// Raw-deflate decoding for the Google Takeout watch history (`YouTubeTakeoutImporter`), as a stream: output comes
/// out 64 KB at a time and the decoding stops the moment it would pass the size the zip's central directory declares
/// (or `cap`, whichever is smaller), so a hostile or broken member can never balloon in memory.
enum TakeoutInflate {
    enum Failure: Error, LocalizedError {
        case tooLarge
        case damaged

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "the watch history is larger than its zip says"
            case .damaged: return "the watch history could not be decompressed"
            }
        }
    }

    static func inflate(_ input: Data, expected: Int, cap: Int) throws -> Data {
        guard expected >= 0, expected <= cap else { throw Failure.tooLarge }
        if expected == 0 { return Data() }
        guard !input.isEmpty else { throw Failure.damaged }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.damaged
        }
        defer { compression_stream_destroy(stream) }
        let chunk = 1 << 16
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var out = Data()
        out.reserveCapacity(expected)
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { throw Failure.damaged }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = src.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.pointee.dst_size
                // the declared size is the limit: one byte more and the member is refused
                guard produced <= expected - out.count else { throw Failure.tooLarge }
                out.append(buffer, count: produced)
                switch status {
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.pointee.src_size == 0 { throw Failure.damaged }
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw Failure.damaged
                }
            }
        }
        return out
    }
}
