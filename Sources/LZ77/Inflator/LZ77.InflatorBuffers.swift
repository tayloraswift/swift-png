extension LZ77 {
    @frozen @usableFromInline struct InflatorBuffers<Format> where Format: LZ77.FormatType {
        //  Reusable buffers
        var metadata: BlockMetadata
        var buffer: [Int]
        var stream: Stream

        let format: Format

        init(format: Format) {
            self.metadata   = .init()
            self.buffer    = []
            self.stream     = .init()
            self.format     = format
        }
    }
}
extension LZ77.InflatorBuffers {
    private mutating func advance(state: inout LZ77.BlockState) throws -> Bool? {
        switch state {
        case .metadata:
            if  let block: LZ77.BlockShape = try self.stream.readBlockMetadata(
                    into: &self.metadata
                ) {
                #if DUMP_LZ77_BLOCKS
                defer {
                    print("< \(block)")
                }
                #endif

                switch block {
                case .dynamic   (final: let final, literals: let l, distances: let d):
                    state = .tables(final: final, literals: l, distances: d)
                    return false

                case .fixed     (final: let final):
                    state = .compressed(final: final, tables: .fixed)
                    return false

                case .bytes     (final: let final, count: let count):
                    state = .uncompressed(final: final, remaining: count)
                    return false
                }
            }

        case .tables(final: let final, literals: let l, distances: let d):
            if  let tables: LZ77.InflatorTables = try self.stream.readBlockTables(
                    metadata: self.metadata,
                    lengths: (l, l + d),
                    reusing: &self.buffer
                ) {
                state = .compressed(final: final, tables: tables)
                return false
            }

        case .uncompressed(final: let final, remaining: var remaining):
            if  self.stream.readBlock(remaining: &remaining) {
                if  final {
                    return true
                }
                state = .metadata
                return false
            } else {
                state = .uncompressed(final: final, remaining: remaining)
                return nil
            }

        case .compressed(final: let final, tables: let tables):
            if  let _: Void = try self.stream.readBlock(with: tables) {
                if  final {
                    return true
                }
                state = .metadata
                return false
            }
        }

        return nil
    }
}
extension LZ77.InflatorBuffers<LZ77.Format> {
    mutating func advance(state: inout LZ77.InflatorState) throws -> Bool {
        // pool cow-exclusions here instead of checking the reference count
        // on every loop iteration
        self.metadata.exclude()
        self.stream.output.exclude()

        switch state {
        case .initial:
            if  case .ios = self.format {
                self.stream.output.window = 1 << 15
                state = .block(.metadata)
                return true
            } else if
                let header: LZ77.StreamHeader = try .read(
                    &self.stream.input,
                    from: &self.stream.b
                ) {
                self.stream.output.window = 1 << header.exponent
                state = .block(.metadata)
                return true
            }

        case .block(var block):
            switch try self.advance(state: &block) {
            case true?:
                state = .checksum
                return true

            case false?:
                state = .block(block)
                return true

            case nil:
                state = .block(block)
                return false
            }

        case .checksum:
            self.stream._dumpPerfStats()

            if  case .ios = self.format {
                state = .terminal
                return true
            } else if
                let declared: UInt32 = self.stream.readBigEndianUInt32() {
                let computed: UInt32   = self.stream.output.checksum()
                if  computed != declared {
                    throw LZ77.DecompressionError.invalidStreamChecksum(
                        declared: declared,
                        computed: computed
                    )
                }
                state = .terminal
                return true
            }

        case .terminal:
            break
        }

        return false
    }
}
extension LZ77.InflatorBuffers<Gzip.Format> {
    mutating func advance(state: inout Gzip.InflatorState) throws -> Bool {
        // pool cow-exclusions here instead of checking the reference count
        // on every loop iteration
        self.metadata.exclude()
        self.stream.output.exclude()

        switch state {
        case .initial:
            if  let header: Gzip.StreamHeader = try .read(
                    &self.stream.input,
                    from: &self.stream.b
                ) {
                self.stream.output.window = 1 << 15

                var count: Int = 0

                if  header.flag.3 {
                    count += 1
                }
                if  header.flag.4 {
                    count += 1
                }

                guard header.xlen == 0, count == 0 else {
                    state = .strings(skip: 8 * Int.init(header.xlen), count: count)
                    return true
                }

                state = .block(.metadata)
                return true
            }

        case .strings(skip: let skip, count: var count):
            if  skip == 0 {
                precondition(count > 0)

                if  case ()? = self.stream.readString() {
                    count -= 1
                } else {
                    break
                }

                state = count == 0 ? .block(.metadata) : .strings(skip: 0, count: count)
                return true
            } else if
                self.stream.b + skip <= self.stream.input.count {
                self.stream.b += skip
                state = count == 0 ? .block(.metadata) : .strings(skip: 0, count: count)
                return true
            }

        case .block(var block):
            switch try self.advance(state: &block) {
            case true?:
                state = .checksum
                return true

            case false?:
                state = .block(block)
                return true

            case nil:
                state = .block(block)
                return false
            }

        case .checksum:
            if  let declared: UInt32 = self.stream.readLittleEndianUInt32() {
                let computed: UInt32   = self.stream.output.checksum()
                if  computed != declared {
                    throw LZ77.DecompressionError.invalidStreamChecksum(
                        declared: declared,
                        computed: computed
                    )
                }
                state = .epilogue
                return true
            }

        case .epilogue:
            if  let _: UInt32 = self.stream.readLittleEndianUInt32() {
                state = .terminal
                return true
            }

        case .terminal:
            preconditionFailure("Attempted to advance past terminal state!")
        }

        return false
    }
}
