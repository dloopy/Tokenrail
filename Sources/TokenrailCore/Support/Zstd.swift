import CZstd
import Foundation

/// Decompression of Zstandard data (Codex compresses its session logs).
enum Zstd {
    enum Failure: Error { case corrupt, tooLarge }

    /// Decodes every frame in `input`. Output is capped so a hostile or
    /// corrupt file can't exhaust memory.
    static func decompress(_ input: UnsafeRawBufferPointer, limit: Int = 1 << 30) throws -> Data {
        guard let stream = ZSTD_createDStream() else { throw Failure.corrupt }
        defer { ZSTD_freeDStream(stream) }
        ZSTD_initDStream(stream)

        let chunk = ZSTD_DStreamOutSize()
        var scratch = [UInt8](repeating: 0, count: chunk)
        var output = Data()
        var inBuffer = ZSTD_inBuffer(src: input.baseAddress, size: input.count, pos: 0)
        var lastResult = 0
        while inBuffer.pos < inBuffer.size || lastResult > 0 {
            let before = (inBuffer.pos, output.count)
            let produced: Int = try scratch.withUnsafeMutableBytes { raw in
                var outBuffer = ZSTD_outBuffer(dst: raw.baseAddress, size: raw.count, pos: 0)
                let result = ZSTD_decompressStream(stream, &outBuffer, &inBuffer)
                if ZSTD_isError(result) != 0 { throw Failure.corrupt }
                lastResult = result
                return outBuffer.pos
            }
            output.append(contentsOf: scratch.prefix(produced))
            if output.count > limit { throw Failure.tooLarge }
            // No progress with input exhausted means a truncated frame (a
            // file still being written): return what decoded cleanly.
            if inBuffer.pos == before.0, output.count == before.1 { break }
        }
        return output
    }
}
