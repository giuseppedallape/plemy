#if !os(watchOS)
import AVFoundation

/// Decodes FLAC frames with the system's decoder, into float PCM for `AVAudioEngine`.
public final class FLACDecoder {
    public let outputFormat: AVAudioFormat
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let maxBlockSize: Int

    public enum DecodeError: Error {
        case unsupportedFormat
        case decodeFailed(OSStatus)
    }

    public init(streamInfo info: FLAC.StreamInfo) throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(info.sampleRate),
            mFormatID: kAudioFormatFLAC,
            mFormatFlags: Self.sourceDepthFlag(info.bitsPerSample),
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(info.maxBlockSize),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(info.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let input = AVAudioFormat(streamDescription: &description),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(info.sampleRate),
                                         channels: AVAudioChannelCount(info.channels), interleaved: false)
        else { throw DecodeError.unsupportedFormat }
        // The cookie Apple's decoder expects: as in an MP4 "dfLa" box, a version/flags
        // word, then the STREAMINFO block with its header (marked as the last block).
        var cookie = Data([0, 0, 0, 0, 0x80, 0, 0, 34])
        cookie.append(info.raw)
        input.magicCookie = cookie
        guard let converter = AVAudioConverter(from: input, to: output) else { throw DecodeError.unsupportedFormat }
        self.inputFormat = input
        self.outputFormat = output
        self.converter = converter
        self.maxBlockSize = info.maxBlockSize
    }

    /// Forgets decoder state, after a seek.
    public func reset() {
        converter.reset()
    }

    /// Decodes `frames`, dropping the first `skip` samples (to land exactly on a seek).
    public func decode(_ frames: FLACReader.Frames, skip: Int = 0) throws -> AVAudioPCMBuffer? {
        let total = frames.sampleCount
        guard total > skip, !frames.packets.isEmpty else { return nil }

        // One buffer holds the whole run of frames back to back.
        let bytes = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: AVAudioPacketCount(frames.packets.count),
                                            maximumPacketSize: frames.data.count)
        frames.data.withUnsafeBytes { raw in
            bytes.data.copyMemory(from: raw.baseAddress!, byteCount: frames.data.count)
        }
        if let descriptions = bytes.packetDescriptions {
            for (i, packet) in frames.packets.enumerated() {
                descriptions[i] = AudioStreamPacketDescription(
                    mStartOffset: Int64(packet.offset),
                    mVariableFramesInPacket: UInt32(packet.samples),
                    mDataByteSize: UInt32(packet.size)
                )
            }
        }
        bytes.packetCount = AVAudioPacketCount(frames.packets.count)
        bytes.byteLength = UInt32(frames.data.count)

        guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(total)) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return bytes
        }
        if status == .error {
            throw DecodeError.decodeFailed(OSStatus((error?.code).map(Int32.init) ?? -1))
        }
        guard pcm.frameLength > 0 else { return nil }
        return skip > 0 ? Self.dropping(skip, from: pcm) : pcm
    }

    private static func dropping(_ count: Int, from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let remaining = Int(buffer.frameLength) - count
        guard remaining > 0,
              let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(remaining)),
              let source = buffer.floatChannelData, let target = out.floatChannelData else { return nil }
        for channel in 0..<Int(buffer.format.channelCount) {
            target[channel].update(from: source[channel] + count, count: remaining)
        }
        out.frameLength = AVAudioFrameCount(remaining)
        return out
    }

    /// kAppleLosslessFormatFlag_16BitSourceData and friends, which FLAC shares.
    private static func sourceDepthFlag(_ bits: Int) -> AudioFormatFlags {
        switch bits {
        case ...16: 1
        case 17...20: 2
        case 21...24: 3
        default: 4
        }
    }
}
#endif
