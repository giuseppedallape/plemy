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
