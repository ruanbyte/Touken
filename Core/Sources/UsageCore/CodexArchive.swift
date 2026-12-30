import Foundation
#if canImport(CZstd)
import CZstd
#endif

/// Decode at most one input and output block at a time. The folder reader
/// applies its usual byte, record and line limits to each JSONL stream.
enum CodexArchive {
    enum Failure: Error { case corrupt, oversized }

    static func blocks(size: Int, read: (Int,Int) throws -> Data,
                       consume: (Data,Int) throws -> Bool) throws {
        #if canImport(CZstd)
        guard let decoder = ZSTD_createDStream() else { throw LocalError.tooLarge }
        defer { ZSTD_freeDStream(decoder) }
        guard ZSTD_isError(ZSTD_initDStream(decoder)) == 0,
              ZSTD_isError(ZSTD_DCtx_setParameter(decoder,ZSTD_d_windowLogMax,27)) == 0 else {
            throw Failure.corrupt
        }
        let blockSize = 64 * 1024
        var output = Data(count:blockSize)
        var consumed = 0, pending = 1
        while consumed < size {
            try Task.checkCancellation()
            let chunk = try read(consumed,min(blockSize,size-consumed))
            guard !chunk.isEmpty else { throw Failure.corrupt }
            let more = try chunk.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Bool in
                var input = ZSTD_inBuffer(src:source.baseAddress,size:source.count,pos:0)
                repeat {
                    try Task.checkCancellation()
                    let start = input.pos
                    let count = output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int in
                        var out = ZSTD_outBuffer(dst:buffer.baseAddress,size:buffer.count,pos:0)
                        pending = ZSTD_decompressStream(decoder,&out,&input)
                        return out.pos
                    }
                    guard ZSTD_isError(pending) == 0 else { throw Failure.corrupt }
                    if count > 0, try !consume(output.prefix(count),consumed+input.pos) { return false }
                    if input.pos == input.size && (count < blockSize || pending == 0) { break }
                    guard input.pos > start || count > 0 else { throw Failure.corrupt }
                } while true
                return true
            }
            if !more { return } // Header-only probe. The full pass must reach a frame boundary.
            consumed += chunk.count
        }
        guard pending == 0 else { throw Failure.corrupt }
        #else
        // Standalone probes compiling UsageCore sources without the SwiftPM module.
        throw LocalError.notPermitted
        #endif
    }
}
