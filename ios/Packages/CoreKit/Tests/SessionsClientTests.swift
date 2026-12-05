import Testing
import Foundation
@testable import CoreKit

/// SessionsClient against a stubbed URLProtocol — verifies the Bearer token
/// reaches the wire and snake_case decoding works, with no network.
struct SessionsClientTests {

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

    private func makeClient() -> SessionsClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return SessionsClient(
            baseURL: URL(string: "http://localhost:8080")!,
            tokenProvider: { "st-jwt" },
            urlSession: URLSession(configuration: configuration)
        )
    }

    @Test func listSessionsSendsBearerTokenAndDecodesSnakeCase() async throws {
        StubProtocol.handler = { request in
            #expect(request.url?.path == "/api/admin/sessions")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer st-jwt")
            let json = """
            {"sessions":[{"id":"abc","table_number":"4","created_at":1700000000,"updated_at":1700000000,
              "has_order":true,"order":{"id":"o1","items":[{"id":"i1","menuId":"m1","name":"Tacos","price":80,"qty":2}],"total":160,"status":"open","created_at":1700000000}}]}
            """
            return (200, Data(json.utf8))
        }
        defer { StubProtocol.handler = nil }

        let sessions = try await makeClient().listSessions()

        #expect(sessions.count == 1)
        #expect(sessions[0].tableNumber == "4")
        #expect(sessions[0].hasOrder == true)
        #expect(sessions[0].order?.total == 160)
        #expect(sessions[0].order?.items[0].name == "Tacos")
    }

    @Test func createSessionPostsJSONAndDecodesCamelCase() async throws {
        StubProtocol.handler = { request in
            #expect(request.url?.path == "/api/qr/create")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer st-jwt")
            let json = """
            {"qrCodeUrl":"data:image/png;base64,AAA","qrId":"qr-9","checkUrl":"https://x/check/qr-9","tableNumber":"7"}
            """
            return (201, Data(json.utf8))
        }
        defer { StubProtocol.handler = nil }

        let created = try await makeClient().createSession(tableNumber: "7")

        #expect(created.qrId == "qr-9")
        #expect(created.tableNumber == "7")
    }

    @Test func unauthorizedIsMappedToRejected() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        defer { StubProtocol.handler = nil }

        do {
            _ = try await makeClient().listSessions()
            Issue.record("expected rejection")
        } catch {
            #expect(error as? APIError == .rejected(status: 401))
        }
    }
}
