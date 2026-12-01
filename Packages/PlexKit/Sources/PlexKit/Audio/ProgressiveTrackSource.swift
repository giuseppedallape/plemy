#if !os(watchOS)
import AVFoundation
import AudioToolbox

/// A compressed stream read from the start (MP3 or AAC), as a Plex transcode delivers
/// it. Seeking opens a new stream that the server starts at the requested time.
public actor ProgressiveTrackSource: AudioTrackSource {
    /// Bytes of the stream starting at a time.
    public typealias Opener = @Sendable (_ offset: TimeInterval) async throws -> AsyncThrowingStream<Data, Error>

    private let opener: Opener
    private let fileType: AudioFileTypeID
    private var decoder: StreamDecoder?
    private var bytes: AsyncThrowingStream<Data, Error>.AsyncIterator?
    private var ended = false
    private var outputFormat: AVAudioFormat?

    public init(fileType: AudioFileTypeID = kAudioFileMP3Type, opener: @escaping Opener) {
        self.opener = opener
        self.fileType = fileType
    }

    public var format: AVAudioFormat {
        get async {
            if let outputFormat { return outputFormat }
            // Read until the stream says what it is.
            do {
                try await openIfNeeded()
                while outputFormat == nil, try await feed() {}
            } catch {}
            return outputFormat ?? AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        }
    }

    public func seek(to seconds: TimeInterval) async throws {
        try await open(at: seconds)
    }

    public func next() async throws -> PCMChunk? {
        try await openIfNeeded()
        while true {
            if let decoder, let pcm = try decoder.decode(minimumFrames: Int((outputFormat?.sampleRate ?? 44100) / 2), flush: ended) {
                return PCMChunk(buffer: pcm)
            }
            if ended { return nil }
            if try await !feed() { ended = true }
        }
    }

    private func openIfNeeded() async throws {
        if decoder == nil { try await open(at: 0) }
    }

    private func open(at offset: TimeInterval) async throws {
        bytes = try await opener(offset).makeAsyncIterator()
        decoder = try StreamDecoder(fileType: fileType, outputFormat: outputFormat)
        ended = false
    }

    /// Hands the next bytes to the parser; `false` at the end of the stream.
    private func feed() async throws -> Bool {
        guard var iterator = bytes else { return false }
        let data = try await iterator.next(isolation: self)
        bytes = iterator
        guard let data else { return false }
        try decoder?.parse(data)
        if outputFormat == nil { outputFormat = decoder?.outputFormat }
        return true
    }
}

/// `AudioFileStream` to find packets, `AVAudioConverter` to decode them.
final class StreamDecoder {
    private var stream: AudioFileStreamID?
    private var inputFormat: AVAudioFormat?
    private(set) var outputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var pending = Data()
    private var descriptions: [AudioStreamPacketDescription] = []
    private var maxPacketSize = 0

    init(fileType: AudioFileTypeID, outputFormat: AVAudioFormat?) throws {
        self.outputFormat = outputFormat
        let status = AudioFileStreamOpen(Unmanaged.passUnretained(self).toOpaque(), { client, streamID, property, _ in
            Unmanaged<StreamDecoder>.fromOpaque(client).takeUnretainedValue().property(property, of: streamID)
        }, { client, byteCount, packetCount, data, packets in
            Unmanaged<StreamDecoder>.fromOpaque(client).takeUnretainedValue()
                .received(byteCount: byteCount, packetCount: packetCount, data: data, packets: packets)
        }, fileType, &stream)
        guard status == noErr else { throw FLACDecoder.DecodeError.decodeFailed(status) }
    }

    deinit {
        if let stream { AudioFileStreamClose(stream) }
    }

    func parse(_ data: Data) throws {
        guard let stream else { return }
        let status = data.withUnsafeBytes { raw in
            AudioFileStreamParseBytes(stream, UInt32(raw.count), raw.baseAddress, [])
        }
        guard status == noErr else { throw FLACDecoder.DecodeError.decodeFailed(status) }
    }

    /// Decodes what's been parsed once there's at least `minimumFrames` (or everything
    /// on `flush`); `nil` when there isn't enough yet.
    func decode(minimumFrames: Int, flush: Bool) throws -> AVAudioPCMBuffer? {
        guard let inputFormat, let outputFormat, let converter, !descriptions.isEmpty else { return nil }
        let framesPerPacket = Int(inputFormat.streamDescription.pointee.mFramesPerPacket)
        let frames = descriptions.count * max(framesPerPacket, 1)
        guard frames >= minimumFrames || flush else { return nil }

        // One buffer holds all the packets back to back.
        let all = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: AVAudioPacketCount(descriptions.count),
                                          maximumPacketSize: pending.count)
        pending.withUnsafeBytes { all.data.copyMemory(from: $0.baseAddress!, byteCount: pending.count) }
        for (i, description) in descriptions.enumerated() { all.packetDescriptions?[i] = description }
        all.packetCount = AVAudioPacketCount(descriptions.count)
        all.byteLength = UInt32(pending.count)
        pending = Data()
        descriptions = []

        guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames + 4096)) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
            if supplied {
                // At the end, let the decoder give back what it still holds.
                inputStatus.pointee = flush ? .endOfStream : .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return all
        }
        if status == .error { throw error ?? FLACDecoder.DecodeError.decodeFailed(-1) }
        return pcm.frameLength > 0 ? pcm : nil
    }

    private func property(_ property: AudioFileStreamPropertyID, of streamID: AudioFileStreamID) {
        guard property == kAudioFileStreamProperty_ReadyToProducePackets else { return }
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileStreamGetProperty(streamID, kAudioFileStreamProperty_DataFormat, &size, &description) == noErr,
              let input = AVAudioFormat(streamDescription: &description) else { return }
        // A magic cookie (AAC) when the stream has one.
        var cookieSize: UInt32 = 0
        if AudioFileStreamGetPropertyInfo(streamID, kAudioFileStreamProperty_MagicCookieData, &cookieSize, nil) == noErr, cookieSize > 0 {
            var cookie = Data(count: Int(cookieSize))
            let ok = cookie.withUnsafeMutableBytes {
                AudioFileStreamGetProperty(streamID, kAudioFileStreamProperty_MagicCookieData, &cookieSize, $0.baseAddress!) == noErr
            }
            if ok { input.magicCookie = cookie }
        }
        let output = outputFormat ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: description.mSampleRate,
                                                   channels: description.mChannelsPerFrame, interleaved: false)
        guard let output else { return }
        inputFormat = input
        outputFormat = output
        converter = AVAudioConverter(from: input, to: output)
    }

    private func received(byteCount: UInt32, packetCount: UInt32, data: UnsafeRawPointer,
                          packets: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard let packets else { return }
        let base = Int64(pending.count)
        pending.append(data.assumingMemoryBound(to: UInt8.self), count: Int(byteCount))
        for i in 0..<Int(packetCount) {
            var description = packets[i]
            description.mStartOffset += base
            maxPacketSize = max(maxPacketSize, Int(description.mDataByteSize))
            descriptions.append(description)
        }
    }
}

extension ProgressiveTrackSource {
    /// A Plex transcode over HTTP, started at the offset asked for.
    public static func plexTranscode(session: URLSession = .shared, url: @escaping @Sendable (TimeInterval) -> URL?,
                                     prepare: @escaping @Sendable (URL) async -> Void) -> ProgressiveTrackSource {
        ProgressiveTrackSource(fileType: kAudioFileMP3Type) { offset in
            guard let url = url(offset) else { throw URLError(.badURL) }
            await prepare(url)
            let (bytes, response) = try await session.bytes(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ByteSourceError.http(status: http.statusCode)
            }
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        var chunk = Data()
                        chunk.reserveCapacity(32 * 1024)
                        for try await byte in bytes {
                            chunk.append(byte)
                            if chunk.count >= 32 * 1024 {
                                continuation.yield(chunk)
                                chunk.removeAll(keepingCapacity: true)
                            }
                        }
                        if !chunk.isEmpty { continuation.yield(chunk) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}
#endif
