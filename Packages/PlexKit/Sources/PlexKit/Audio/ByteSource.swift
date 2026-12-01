import Foundation

/// Random access to the bytes of an audio file, wherever it lives.
public protocol ByteSource: Sendable {
    /// Total size in bytes.
    func length() async throws -> Int64
    /// The bytes in `range`, clamped to the end of the file.
    func read(_ range: Range<Int64>) async throws -> Data
}

public enum ByteSourceError: Error, Equatable {
    case http(status: Int)
    case noLength
}

// MARK: - File

/// A file on disk (a download).
public final class FileByteSource: ByteSource, @unchecked Sendable {
    private let handle: FileHandle
    private let size: Int64
    private let lock = NSLock()

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = Int64(try handle.seekToEnd())
    }

    deinit { try? handle.close() }

    public func length() async throws -> Int64 { size }

    public func read(_ range: Range<Int64>) async throws -> Data {
        let upper = min(range.upperBound, size)
        guard range.lowerBound < upper else { return Data() }
        return try lock.withLock {
            try handle.seek(toOffset: UInt64(range.lowerBound))
            return try handle.read(upToCount: Int(upper - range.lowerBound)) ?? Data()
        }
    }
}

// MARK: - HTTP

/// A file on a server, read with range requests in fixed chunks that are kept for a
/// while: decoding reads a little at a time, seeking jumps around, and both mostly hit
/// chunks already fetched.
public actor HTTPByteSource: ByteSource {
    public static let chunkSize: Int64 = 512 * 1024
    /// About 16 MB: a few minutes of hi-res audio around the play position.
    private static let maxChunks = 32

    private let url: URL
    private let session: URLSession
    private var size: Int64?
    private var chunks: [Int64: Data] = [:]
    /// Chunk indices, least recently used first.
    private var recency: [Int64] = []
    /// Fetches in flight, so two readers of one chunk share a request.
    private var inFlight: [Int64: Task<Data, Error>] = [:]

    public init(url: URL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    public func length() async throws -> Int64 {
        if let size { return size }
        _ = try await chunk(0)
        guard let size else { throw ByteSourceError.noLength }
        return size
    }

    public func read(_ range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        let total = try await length()
        let upper = min(range.upperBound, total)
        guard range.lowerBound < upper else { return Data() }

        let first = range.lowerBound / Self.chunkSize
        let last = (upper - 1) / Self.chunkSize
        // Fetch every chunk the range needs at once.
        let parts = try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
            for index in first...last {
                group.addTask { (index, try await self.chunk(index)) }
            }
            var parts: [Int64: Data] = [:]
            for try await (index, data) in group { parts[index] = data }
            return parts
        }
        var result = Data(capacity: Int(upper - range.lowerBound))
        for index in first...last {
            guard let data = parts[index] else { continue }
            let chunkStart = index * Self.chunkSize
            let from = Int(max(range.lowerBound, chunkStart) - chunkStart)
            let to = Int(min(upper, chunkStart + Int64(data.count)) - chunkStart)
            if from < to { result.append(data[data.startIndex + from ..< data.startIndex + to]) }
        }
        return result
    }

    /// Starts fetching the chunks around `offset` without waiting for them.
    public func prefetch(_ range: Range<Int64>) {
        guard let size, !range.isEmpty else { return }
        let upper = min(range.upperBound, size)
        guard range.lowerBound < upper else { return }
        for index in (range.lowerBound / Self.chunkSize)...((upper - 1) / Self.chunkSize)
        where chunks[index] == nil && inFlight[index] == nil {
            let task = Task { try await self.fetch(index) }
            inFlight[index] = task
            Task { _ = try? await task.value; self.finishFetch(index, task) }
        }
    }

    private func chunk(_ index: Int64) async throws -> Data {
        if let data = chunks[index] {
            touch(index)
            return data
        }
        if let task = inFlight[index] { return try await task.value }
        let task = Task { try await self.fetch(index) }
        inFlight[index] = task
        defer { finishFetch(index, task) }
        return try await task.value
    }

    private func finishFetch(_ index: Int64, _ task: Task<Data, Error>) {
        if inFlight[index] == task { inFlight[index] = nil }
    }

    private func fetch(_ index: Int64) async throws -> Data {
        let start = index * Self.chunkSize
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(start + Self.chunkSize - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20

        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return data }
                switch http.statusCode {
                case 206:
                    if size == nil { size = Self.totalLength(http) }
                case 200:
                    // No range support: the whole file came back. Keep it all.
                    size = Int64(data.count)
                    storeWhole(data)
                    let end = min(Int(start + Self.chunkSize), data.count)
                    return start < Int64(data.count) ? data.subdata(in: Int(start)..<end) : Data()
                case 416:
                    return Data()
                default:
                    throw ByteSourceError.http(status: http.statusCode)
                }
                store(index, data)
                return data
            } catch {
                attempt += 1
                guard attempt < 3, !(error is CancellationError), !Task.isCancelled else { throw error }
                try await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }
    }

    private func store(_ index: Int64, _ data: Data) {
        chunks[index] = data
        touch(index)
        while recency.count > Self.maxChunks {
            chunks[recency.removeFirst()] = nil
        }
    }

    private func storeWhole(_ data: Data) {
        var index: Int64 = 0
        while index * Self.chunkSize < Int64(data.count) {
            let start = Int(index * Self.chunkSize)
            let end = min(start + Int(Self.chunkSize), data.count)
            store(index, data.subdata(in: start..<end))
            index += 1
        }
    }

    private func touch(_ index: Int64) {
        recency.removeAll { $0 == index }
        recency.append(index)
    }

    /// "bytes 0-524287/123456789" → 123456789.
    private static func totalLength(_ response: HTTPURLResponse) -> Int64? {
        guard let range = response.value(forHTTPHeaderField: "Content-Range"),
              let slash = range.lastIndex(of: "/") else { return nil }
        return Int64(range[range.index(after: slash)...])
    }
}
