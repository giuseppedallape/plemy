import Foundation

/// The pieces of the FLAC format the player needs: the stream description, the seek
/// table and frame headers. Audio itself is decoded by the system (see `FLACDecoder`).
public enum FLAC {

    public struct StreamInfo: Equatable, Sendable {
        public var minBlockSize: Int
        public var maxBlockSize: Int
        public var minFrameSize: Int
        public var maxFrameSize: Int
        public var sampleRate: Int
        public var channels: Int
        public var bitsPerSample: Int
        /// 0 when the encoder didn't know it.
        public var totalSamples: Int64
        /// The 34-byte block as stored, for the decoder's magic cookie.
        public var raw: Data

        public var duration: TimeInterval {
            sampleRate > 0 ? Double(totalSamples) / Double(sampleRate) : 0
        }

        init?(_ data: Data) {
            guard data.count >= 34 else { return nil }
            let b = [UInt8](data.prefix(34))
            minBlockSize = Int(b[0]) << 8 | Int(b[1])
            maxBlockSize = Int(b[2]) << 8 | Int(b[3])
            minFrameSize = Int(b[4]) << 16 | Int(b[5]) << 8 | Int(b[6])
            maxFrameSize = Int(b[7]) << 16 | Int(b[8]) << 8 | Int(b[9])
            sampleRate = Int(b[10]) << 12 | Int(b[11]) << 4 | Int(b[12]) >> 4
            channels = Int((b[12] >> 1) & 0x07) + 1
            bitsPerSample = Int((b[12] & 0x01) << 4 | b[13] >> 4) + 1
            totalSamples = Int64(b[13] & 0x0F) << 32 | Int64(b[14]) << 24 | Int64(b[15]) << 16
                | Int64(b[16]) << 8 | Int64(b[17])
            raw = Data(b)
            guard sampleRate > 0, maxBlockSize >= 16 else { return nil }
        }
    }

    public struct SeekPoint: Equatable, Sendable {
        public var sample: Int64
        /// From the first frame.
        public var offset: Int64
    }

    /// What comes before the audio frames.
    public struct Metadata: Sendable {
        public var streamInfo: StreamInfo
        public var seekTable: [SeekPoint]
        /// Where the first frame starts in the file.
        public var audioOffset: Int64
    }

    public enum FormatError: Error {
        case notFLAC
        case badMetadata
        case noFrame
    }

    /// Reads the metadata blocks, touching only their headers (pictures can be megabytes).
    public static func readMetadata(from source: ByteSource) async throws -> Metadata {
        var offset: Int64 = 0
        var head = try await source.read(0..<10)
        // Tagged with ID3v2 in front: skip it (its size is "syncsafe", 7 bits a byte).
        if head.count >= 10, head.prefix(3) == Data("ID3".utf8) {
            let b = [UInt8](head)
            let size = Int64(b[6]) << 21 | Int64(b[7]) << 14 | Int64(b[8]) << 7 | Int64(b[9])
            offset = 10 + size + ((b[5] & 0x10) != 0 ? 10 : 0)
            head = try await source.read(offset..<offset + 4)
        }
        guard head.prefix(4) == Data("fLaC".utf8) else { throw FormatError.notFLAC }
        offset += 4

        var streamInfo: StreamInfo?
        var seekTable: [SeekPoint] = []
        var isLast = false
        while !isLast {
            let header = [UInt8](try await source.read(offset..<offset + 4))
            guard header.count == 4 else { throw FormatError.badMetadata }
            isLast = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let length = Int64(header[1]) << 16 | Int64(header[2]) << 8 | Int64(header[3])
            let body = offset + 4
            switch type {
            case 0:
                streamInfo = StreamInfo(try await source.read(body..<body + length))
            case 3:
                seekTable = parseSeekTable(try await source.read(body..<body + length))
            case 127:
                throw FormatError.badMetadata
            default:
                break
            }
            offset = body + length
        }
        guard let streamInfo else { throw FormatError.badMetadata }
        return Metadata(streamInfo: streamInfo, seekTable: seekTable, audioOffset: offset)
    }

    static func parseSeekTable(_ data: Data) -> [SeekPoint] {
        let b = [UInt8](data)
        var points: [SeekPoint] = []
        var i = 0
        while i + 18 <= b.count {
            let sample = b[i..<i + 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let offset = b[i + 8..<i + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            // All ones marks an unused placeholder.
            if sample != .max, sample < UInt64(Int64.max), offset < UInt64(Int64.max) {
                points.append(SeekPoint(sample: Int64(sample), offset: Int64(offset)))
            }
            i += 18
        }
        return points.sorted { $0.sample < $1.sample }
    }

    // MARK: Frames

    public struct FrameHeader: Equatable, Sendable {
        /// Number of the first sample in the frame, counted from the start of the stream.
        public var firstSample: Int64
        public var blockSize: Int
        public var headerLength: Int
    }

    /// Parses the frame header at `index` of `bytes`, checking its CRC-8. `nil` when
    /// there's no valid header there (or the bytes stop before its end).
    public static func frameHeader(in bytes: UnsafeBufferPointer<UInt8>, at index: Int, streamInfo: StreamInfo) -> FrameHeader? {
        let end = bytes.count
        guard index + 6 <= end, bytes[index] == 0xFF, bytes[index + 1] & 0xFE == 0xF8 else { return nil }
        let variable = bytes[index + 1] & 0x01 != 0
        let blockCode = Int(bytes[index + 2] >> 4)
        let rateCode = Int(bytes[index + 2] & 0x0F)
        let channelCode = Int(bytes[index + 3] >> 4)
        let sizeCode = Int((bytes[index + 3] >> 1) & 0x07)
        guard blockCode != 0, rateCode != 15, channelCode <= 10, sizeCode != 3,
              bytes[index + 3] & 0x01 == 0 else { return nil }

        // The frame or sample number, coded like UTF-8 (up to 7 bytes).
        var i = index + 4
        let lead = bytes[i]
        var extra = 0
        var number: Int64
        switch lead {
        case 0x00...0x7F: number = Int64(lead)
        case 0xC0...0xDF: number = Int64(lead & 0x1F); extra = 1
        case 0xE0...0xEF: number = Int64(lead & 0x0F); extra = 2
        case 0xF0...0xF7: number = Int64(lead & 0x07); extra = 3
        case 0xF8...0xFB: number = Int64(lead & 0x03); extra = 4
        case 0xFC...0xFD: number = Int64(lead & 0x01); extra = 5
        case 0xFE: number = 0; extra = 6
        default: return nil
        }
        guard i + 1 + extra <= end else { return nil }
        for k in 1...max(extra, 1) where extra > 0 {
            let byte = bytes[i + k]
            guard byte & 0xC0 == 0x80 else { return nil }
            number = number << 6 | Int64(byte & 0x3F)
        }
        i += 1 + extra

        var blockSize: Int
        switch blockCode {
        case 1: blockSize = 192
        case 2...5: blockSize = 576 << (blockCode - 2)
        case 6:
            guard i < end else { return nil }
            blockSize = Int(bytes[i]) + 1; i += 1
        case 7:
            guard i + 1 < end else { return nil }
            blockSize = (Int(bytes[i]) << 8 | Int(bytes[i + 1])) + 1; i += 2
        default: blockSize = 256 << (blockCode - 8)
        }
        switch rateCode {
        case 12: i += 1
        case 13, 14: i += 2
        default: break
        }
        guard i < end, crc8(bytes, index..<i) == bytes[i] else { return nil }

        let firstSample: Int64
        if variable {
            firstSample = number
        } else {
            // Fixed block size: the number counts frames. Every frame but the last has
            // the stream's block size, so that's the multiplier even for the last one.
            let fixed = streamInfo.minBlockSize == streamInfo.maxBlockSize ? streamInfo.maxBlockSize : blockSize
            firstSample = number * Int64(fixed)
        }
        return FrameHeader(firstSample: firstSample, blockSize: blockSize, headerLength: i + 1 - index)
    }

    static func crc8(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> UInt8 {
        var crc: UInt8 = 0
        for i in range { crc = crc8Table[Int(crc ^ bytes[i])] }
        return crc
    }

    /// CRC-16 step (polynomial 0x8005, as in FLAC frame footers). Run over a whole frame
    /// including its footer, the result is 0.
    @inline(__always)
    static func crc16(_ crc: UInt16, _ byte: UInt8) -> UInt16 {
        (crc << 8) ^ crc16Table[Int(UInt8(crc >> 8) ^ byte)]
    }

    static let crc8Table: [UInt8] = (0..<256).map { value in
        var crc = UInt8(value)
        for _ in 0..<8 { crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1 }
        return crc
    }

    static let crc16Table: [UInt16] = (0..<256).map { value in
        var crc = UInt16(value) << 8
        for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x8005 : crc << 1 }
        return crc
    }
}
