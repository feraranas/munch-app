import Testing
import Foundation
@testable import CoreKit

/// AuthClient against a stubbed URLProtocol — the full suite runs with no
/// network, per the plan's testing rule.
struct AuthClientTests {

    /// Routes requests through a URLProtocol that replies from a fixed table.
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

        /// URLSession hands POST bodies over as `httpBodyStream`, not
        /// `httpBody`; tests read them through this helper.
        static func body(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let bufferSize = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: bufferSize)
                guard read > 0 else { break }
                data.append(buffer, count: read)
            }
            return data
        }

        override func stopLoading() {}
    }

    private func makeClient(baseURL: URL) -> AuthClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return AuthClient(baseURL: baseURL, urlSession: URLSession(configuration: configuration))
    }

    private func token(exp: Int) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: ["user_id": "u1", "exp": exp])
        let encoded = payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "h.\(encoded).s"
    }

    @Test func loginSendsUsernamePasswordAndDecodesSession() async throws {
        let exp = 1_900_000_000
        StubProtocol.handler = { request in
            // Verify the wire contract against backend/auth.go.
            #expect(request.url?.path == "/api/auth/login")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try! JSONSerialization.jsonObject(with: StubProtocol.body(of: request)) as? [String: String]
            #expect(body?["username"] == "marta")
            #expect(body?["password"] == "secret")
            let token = ["user_id": "u1", "exp": exp, "username": "marta", "role": "waiter"]
            let data = try! JSONSerialization.data(withJSONObject: [
                "token": "h.\((try! JSONSerialization.data(withJSONObject: token)).base64EncodedString()).s",
                "username": "marta",
                "role": "waiter",
            ])
            return (200, data)
        }
        defer { StubProtocol.handler = nil }

        let client = makeClient(baseURL: URL(string: "http://localhost:8080")!)
        let session = try await client.login(username: "marta", password: "secret")

        #expect(session.username == "marta")
        #expect(session.role == "waiter")
        #expect(session.expiresAt == Date(timeIntervalSince1970: TimeInterval(exp)))
    }

    @Test func loginMaps401ToRejected() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        defer { StubProtocol.handler = nil }

        let client = makeClient(baseURL: URL(string: "http://localhost:8080")!)
        do {
            _ = try await client.login(username: "marta", password: "wrong")
            Issue.record("expected rejection")
        } catch {
            #expect(error as? AuthError == .rejected(status: 401))
        }
    }
}
