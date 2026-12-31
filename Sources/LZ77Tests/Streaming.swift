import LZ77
import Testing

@Suite enum Streaming {
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte: UInt8 in bytes {
            crc ^= UInt32.init(byte)
            for _: Int in 0 ..< 8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        return ~crc
    }

    private static func storedGzip(_ input: [UInt8], blockSize: Int) -> [UInt8] {
        var archive: [UInt8] = [
            0x1F, 0x8B, 0x08, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x03,
        ]
        var offset: Int = 0
        while offset < input.count {
            let end: Int = Swift.min(offset + blockSize, input.count)
            let final: UInt8 = end == input.count ? 0x01 : 0x00
            let len: UInt16 = UInt16.init(end - offset)
            let nlen: UInt16 = ~len
            archive.append(final) // BFINAL + BTYPE=00 (stored / uncompressed block)
            archive.append(UInt8.init(truncatingIfNeeded: len))
            archive.append(UInt8.init(truncatingIfNeeded: len >> 8))
            archive.append(UInt8.init(truncatingIfNeeded: nlen))
            archive.append(UInt8.init(truncatingIfNeeded: nlen >> 8))
            archive.append(contentsOf: input[offset ..< end])
            offset = end
        }
        let checksum: UInt32 = Self.crc32(input)
        let isize: UInt32 = UInt32.init(truncatingIfNeeded: input.count)
        for word: UInt32 in [checksum, isize] {
            archive.append(UInt8.init(truncatingIfNeeded: word))
            archive.append(UInt8.init(truncatingIfNeeded: word >> 8))
            archive.append(UInt8.init(truncatingIfNeeded: word >> 16))
            archive.append(UInt8.init(truncatingIfNeeded: word >> 24))
        }
        return archive
    }

    @Test static func UncompressedBlockAcrossShift() throws {
        //  Two 50 KiB stored (type 0) blocks streamed in 4 KiB chunks with `pull()` between
        //  pushes forces `InflatorOut.shift()` mid-block inside the second stored block.
        let count: Int = 100_000
        var input: [UInt8] = []
        input.reserveCapacity(count)
        var state: UInt64 = 0xD1B5_4A32_D192_ED03
        for _: Int in 0 ..< count {
            state = state &* 6364136223846793005 &+ 1
            input.append(UInt8.init(truncatingIfNeeded: state >> 56))
        }

        let archive: [UInt8] = Self.storedGzip(input, blockSize: 50_000)
        //  Single-shot works even before the fix, validating the fixture itself.
        #expect(try Gzip.extract(from: archive[...]) == input)

        var inflator: Gzip.Inflator = .init()
        var output: [UInt8] = []
        let chunk: Int = 4096
        var start: Int = 0
        var finished: Bool = false
        while start < archive.count {
            let end: Int = Swift.min(start + chunk, archive.count)
            let more: Void? = try inflator.push(archive[start ..< end])
            output += inflator.pull()
            if  case nil = more {
                finished = true
                break
            }
            start = end
        }
        #expect(finished)
        #expect(output == input)
    }
}
