import Testing
import Foundation
@testable import CoreKit

/// MenuClient against a stubbed URLProtocol — verifies the wrapped
/// {"items": [...]} decode and the Bearer header, no network.
struct MenuClientTests {

    final class StubProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = StubProtocol.handler, let url = request.url else { return }
            let (status, data) = handler(request)
            let response = HTTPURLResponse(
                url: url, statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test func listItemsSendsBearerAndDecodesWrappedArray() async throws {
        StubProtocol.handler = { request in
            #expect(request.url?.path == "/api/menu/items")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer st-jwt")
            let json = """
            {"items":[{"id":"tacos_pastor","name":"Tacos al Pastor (3)","price":12.99,
              "toppings":[{"name":"Extra Piña","price":1.5}]}]}
            """
            return (200, Data(json.utf8))
        }
        defer { StubProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = MenuClient(
            baseURL: URL(string: "http://localhost:8080")!,
            tokenProvider: { "st-jwt" },
            urlSession: URLSession(configuration: configuration)
        )

        let items = try await client.listItems()

        #expect(items.count == 1)
        #expect(items[0].id == "tacos_pastor")
        #expect(items[0].toppings?[0].name == "Extra Piña")
    }
}
