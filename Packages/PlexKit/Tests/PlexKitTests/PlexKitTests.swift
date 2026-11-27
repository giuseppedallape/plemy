import Foundation
import Testing
@testable import PlexKit

struct DecodingTests {

    @Test func decodesAlbumTracks() throws {
        let json = """
        {"MediaContainer":{"size":1,"Metadata":[{
          "ratingKey":"101","key":"/library/metadata/101","type":"track","title":"So What",
          "parentRatingKey":"100","parentTitle":"Kind of Blue","grandparentTitle":"Miles Davis",
          "index":1,"parentIndex":1,"duration":562000,"thumb":"/library/metadata/100/thumb/1",
          "Media":[{"id":5,"duration":562000,"bitrate":2300,"audioChannels":2,"audioCodec":"flac","container":"flac",
            "Part":[{"id":7,"key":"/library/parts/7/1700000000/file.flac","duration":562000,"size":160000000,"container":"flac"}]}]
        }]}}
        """
        let container = try JSONDecoder().decode(MediaContainerResponse.self, from: Data(json.utf8)).mediaContainer
        let track = try #require(container.metadata.first)
        #expect(track.kind == .track)
        #expect(track.artistName == "Miles Davis")
        #expect(track.durationSeconds == 562)
        #expect(track.primaryPart?.key == "/library/parts/7/1700000000/file.flac")
        #expect(container.hubs.isEmpty)
    }

    @Test func decodesResourcesWithConnections() throws {
        let json = """
        [{"name":"Casa","clientIdentifier":"abc","provides":"server","owned":true,"accessToken":"tok",
          "connections":[{"protocol":"https","address":"1.2.3.4","port":32400,"uri":"https://1-2-3-4.abc.plex.direct:32400","local":false,"relay":false,"IPv6":false}]},
         {"name":"iPhone","clientIdentifier":"def","provides":"client,player","connections":[]}]
        """
        let resources = try JSONDecoder().decode([PlexResource].self, from: Data(json.utf8))
        #expect(resources.filter(\.isServer).map(\.name) == ["Casa"])
        #expect(resources[0].connections.first?.scheme == "https")
    }
}

struct ConnectionRankingTests {

    @Test func prefersLocalThenRemoteThenRelay() {
        let relay = PlexConnection(scheme: "https", address: "r", port: 443, uri: "https://relay", local: false, relay: true)
        let remote = PlexConnection(scheme: "https", address: "p", port: 32400, uri: "https://remote", local: false, relay: false)
        let localHTTP = PlexConnection(scheme: "http", address: "l", port: 32400, uri: "http://local", local: true, relay: false)
        let localHTTPS = PlexConnection(scheme: "https", address: "l", port: 32400, uri: "https://local", local: true, relay: false)

        let ranked = PlexConnectionResolver.ranked([relay, remote, localHTTP, localHTTPS])
        #expect(ranked.map(\.uri) == ["https://local", "http://local", "https://remote", "https://relay"])
    }

    @Test func authURLCarriesClientAndCode() throws {
        let info = PlexClientInfo(identifier: "id-1", product: "Plemy", version: "1", platform: "iOS",
                                  platformVersion: "26", device: "iPhone", deviceName: "Test")
        let client = PlexTVClient(client: info)
        let pinJSON = #"{"id":1,"code":"ABCD","authToken":null,"expiresIn":900}"#
        let pin = try JSONDecoder().decode(PlexPin.self, from: Data(pinJSON.utf8))
        let url = client.authURL(for: pin, forwardURL: URL(string: "plemy://auth"))
        #expect(url.absoluteString.contains("clientID=id-1"))
        #expect(url.absoluteString.contains("code=ABCD"))
        #expect(url.absoluteString.contains("forwardUrl=plemy%3A%2F%2Fauth"))
    }
}

struct HTTPStatusTests {

    @Test func rateLimitedErrorCarriesRetryAfter() {
        let error = PlexError.rateLimited(retryAfter: 30)
        #expect(error == .rateLimited(retryAfter: 30))
        #expect(error != .http(status: 429))
    }
}

struct AudioQualityTests {

    @Test func readsHiResFromStreams() throws {
        let json = """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1","type":"track","title":"T",
          "Genre":[{"tag":"Jazz"}],"originallyAvailableAt":"1959-08-17",
          "Media":[{"audioCodec":"flac","Part":[{"key":"/p","Stream":[
            {"streamType":2,"codec":"flac","channels":2,"bitDepth":24,"samplingRate":96000}]}]}]}]}}
        """
        let track = try #require(try JSONDecoder().decode(MediaContainerResponse.self, from: Data(json.utf8)).mediaContainer.metadata.first)
        let quality = try #require(track.audioQuality)
        #expect(quality.isLossless)
        #expect(quality.isHiRes)
        #expect(quality.sampleRate == 96000)
        #expect(track.genres?.first?.tag == "Jazz")
    }

    @Test func cdQualityFlacIsLosslessNotHiRes() {
        let quality = AudioQuality(codec: "FLAC", bitDepth: 16, sampleRate: 44100)
        #expect(quality.isLossless)
        #expect(!quality.isHiRes)
        #expect(!AudioQuality(codec: "mp3", bitDepth: nil, sampleRate: 44100).isLossless)
    }
}

/// Serves canned responses so connection probing can be tested without a network.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    /// Host → (delay, status). Unknown hosts fail.
    nonisolated(unsafe) static var routes: [String: (delay: TimeInterval, status: Int)] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host, let route = Self.routes[host] else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + route.delay) { [self] in
            let response = HTTPURLResponse(url: request.url!, statusCode: route.status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct ConnectionResolveTests {

    private func resource(_ connections: [PlexConnection]) throws -> PlexResource {
        let list = connections.map {
            #"{"protocol":"\#($0.scheme)","address":"\#($0.address)","port":\#($0.port),"uri":"\#($0.uri)","local":\#($0.local),"relay":\#($0.relay)}"#
        }.joined(separator: ",")
        let json = #"{"name":"S","clientIdentifier":"s","provides":"server","connections":[\#(list)]}"#
        return try JSONDecoder().decode(PlexResource.self, from: Data(json.utf8))
    }

    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    private let info = PlexClientInfo(identifier: "t", product: "Plemy", version: "1", platform: "iOS",
                                      platformVersion: "26", device: "iPhone", deviceName: "Test")

    @Test func doesNotWaitForSlowLocalOnceRemoteAnswers() async throws {
        StubURLProtocol.routes = [
            "local.test": (delay: 4, status: 200),
            "remote.test": (delay: 0.05, status: 200),
        ]
        let res = try resource([
            PlexConnection(scheme: "https", address: "l", port: 1, uri: "https://local.test", local: true, relay: false),
            PlexConnection(scheme: "https", address: "r", port: 1, uri: "https://remote.test", local: false, relay: false),
        ])
        let start = ContinuousClock.now
        let picked = try await PlexConnectionResolver.resolve(res, client: info, session: session, timeout: 5)
        #expect(picked.uri == "https://remote.test")
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func prefersLocalWhenItAnswersWithinGrace() async throws {
        StubURLProtocol.routes = [
            "local.test": (delay: 0.2, status: 200),
            "remote.test": (delay: 0.05, status: 200),
        ]
        let res = try resource([
            PlexConnection(scheme: "https", address: "l", port: 1, uri: "https://local.test", local: true, relay: false),
            PlexConnection(scheme: "https", address: "r", port: 1, uri: "https://remote.test", local: false, relay: false),
        ])
        let picked = try await PlexConnectionResolver.resolve(res, client: info, session: session, timeout: 5)
        #expect(picked.uri == "https://local.test")
    }
}

struct StreamURLTests {

    private let server = PlexServerClient(
        name: "S", machineIdentifier: "m", baseURL: URL(string: "https://srv.test:32400")!, token: "tok",
        client: PlexClientInfo(identifier: "c", product: "Plemy", version: "1", platform: "iOS",
                               platformVersion: "26", device: "iPhone", deviceName: "T")
    )

    private func track() throws -> PlexMetadata {
        let json = #"{"ratingKey":"42","type":"track","title":"T","Media":[{"Part":[{"key":"/library/parts/9/1/file.flac"}]}]}"#
        return try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
    }

    @Test func originalIsTheFileItself() throws {
        let url = try #require(server.streamURL(for: track(), quality: .original))
        #expect(url.path() == "/library/parts/9/1/file.flac")
    }

    @Test func transcodedCarriesBitrateAndProtocol() throws {
        let url = try #require(server.streamURL(for: track(), quality: .normal, protocol: .http))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(url.path().hasSuffix("/transcode/universal/start.mp3"))
        #expect(value("path") == "/library/metadata/42")
        #expect(value("musicBitrate") == "192")
        #expect(value("protocol") == "http")
        #expect(value("X-Plex-Token") == "tok")
    }

    @Test func estimatesTranscodedSize() {
        #expect(PlaybackQuality.high.estimatedBytes(duration: 100) == 4_000_000)
        #expect(PlaybackQuality.original.estimatedBytes(duration: 100) == nil)
    }
}
