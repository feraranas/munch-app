import Foundation

/// Shared JSON/HTTP plumbing for authenticated API calls.
/// One place owns: Bearer injection, error mapping, encoding/decoding.
public struct AuthorizedAPIClient: Sendable {
    public let baseURL: URL
    public let tokenProvider: @Sendable () async throws -> String
    public let urlSession: URLSession
    public let jsonEncoder = JSONEncoder()
    public let jsonDecoder = JSONDecoder()

    public init(
        baseURL: URL,
        tokenProvider: @escaping @Sendable () async throws -> String,
        urlSession: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.urlSession = urlSession
    }

    /// Authenticated request; returns 2xx body. Non-2xx → `APIError.rejected`.
    public func send(path: String, method: String, body: Data?, extraHeaders: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(try await tokenProvider())", forHTTPHeaderField: "Authorization")
        for (name, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.rejected(status: http.statusCode)
        }
        return data
    }
}
