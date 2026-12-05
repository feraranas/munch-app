import Foundation

/// A staff session issued by `POST /api/auth/login` (backend/auth.go).
/// The JWT is valid for 24h and there is no refresh endpoint yet
/// (backend gap tracked in agent_docs/IOS_APP_PLAN.md) — `expiresAt`
/// drives re-auth UX until that lands.
public struct StaffSession: Sendable, Equatable, Codable {
    /// Bearer token for protected endpoints (`Authorization: Bearer <token>`).
    public let token: String
    public let username: String
    public let role: String
    /// Expiry read from the token's `exp` claim, if present.
    public let expiresAt: Date?

    public init(token: String, username: String, role: String, expiresAt: Date?) {
        self.token = token
        self.username = username
        self.role = role
        self.expiresAt = expiresAt
    }
}

/// Login contract of the Go backend.
public protocol AuthServicing: Sendable {
    /// Exchanges staff credentials for a session. Throws `AuthError`.
    func login(username: String, password: String) async throws -> StaffSession
}

public struct AuthClient: AuthServicing {
    private let baseURL: URL
    private let urlSession: URLSession
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    public init(baseURL: URL, urlSession: URLSession = .shared) {
        self.baseURL = baseURL
        self.urlSession = urlSession
    }

    public func login(username: String, password: String) async throws -> StaffSession {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/auth/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try jsonEncoder.encode(LoginRequest(username: username, password: password))

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AuthError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw AuthError.rejected(status: http.statusCode)
        }
        let body = try jsonDecoder.decode(LoginResponse.self, from: data)
        return StaffSession(
            token: body.token,
            username: body.username,
            role: body.role,
            expiresAt: JWT.expiry(of: body.token)
        )
    }
}

// MARK: - Wire types (mirror backend/auth.go)

struct LoginRequest: Encodable, Sendable {
    let username: String
    let password: String
}

struct LoginResponse: Decodable, Sendable {
    let token: String
    let username: String
    let role: String
}

public enum AuthError: Error, Equatable {
    /// Non-200 from the API (401 invalid credentials, 400 bad request, ...).
    case rejected(status: Int)
    /// Response was not an HTTP message at all.
    case invalidResponse
}
