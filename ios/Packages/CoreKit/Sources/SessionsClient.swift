import Foundation

/// Shared API errors for authenticated calls.
public enum APIError: Error, Equatable {
    case rejected(status: Int)
    case invalidResponse
}

// MARK: - Wire types
// Mirrors backend: QRSession (models.go) + getAllQRSessions (handlers.go,
// snake_case) + QRResponse/QRCreateRequest (handlers.go, camelCase).

public struct SessionOrderItem: Codable, Sendable, Equatable {
    public let id: String
    public let menuId: String
    public let name: String
    public let price: Double
    public let qty: Int
    public let toppings: [String]?

    public init(id: String, menuId: String, name: String, price: Double, qty: Int, toppings: [String]? = nil) {
        self.id = id
        self.menuId = menuId
        self.name = name
        self.price = price
        self.qty = qty
        self.toppings = toppings
    }
}

public struct SessionOrder: Codable, Sendable, Equatable {
    public let id: String
    public let items: [SessionOrderItem]
    public let total: Double
    public let status: String
    public let createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, items, total, status
        case createdAt = "created_at"
    }

    public init(id: String, items: [SessionOrderItem], total: Double, status: String, createdAt: Int64) {
        self.id = id
        self.items = items
        self.total = total
        self.status = status
        self.createdAt = createdAt
    }
}

/// One table session as returned by `GET /api/admin/sessions`.
public struct QRSessionSummary: Codable, Sendable, Equatable {
    public let id: String
    public let tableNumber: String?
    public let createdAt: Int64
    public let hasOrder: Bool
    public let order: SessionOrder?

    enum CodingKeys: String, CodingKey {
        case id
        case tableNumber = "table_number"
        case createdAt = "created_at"
        case hasOrder = "has_order"
        case order
    }

    public init(id: String, tableNumber: String?, createdAt: Int64, hasOrder: Bool, order: SessionOrder?) {
        self.id = id
        self.tableNumber = tableNumber
        self.createdAt = createdAt
        self.hasOrder = hasOrder
        self.order = order
    }
}

/// Request for `POST /api/qr/create` (table number is optional).
public struct CreateQRSessionRequest: Encodable, Sendable {
    public let tableNumber: String?

    public init(tableNumber: String?) {
        self.tableNumber = tableNumber
    }
}

/// Response for `POST /api/qr/create`.
public struct QRSessionCreated: Codable, Sendable, Equatable {
    public let qrCodeUrl: String
    public let qrId: String
    public let checkUrl: String
    public let tableNumber: String?

    public init(qrCodeUrl: String, qrId: String, checkUrl: String, tableNumber: String?) {
        self.qrCodeUrl = qrCodeUrl
        self.qrId = qrId
        self.checkUrl = checkUrl
        self.tableNumber = tableNumber
    }
}

public struct QRSessionListResponse: Codable, Sendable, Equatable {
    /// `GET /api/admin/sessions` wraps the array in a "sessions" key.
    public let sessions: [QRSessionSummary]

    public init(sessions: [QRSessionSummary]) {
        self.sessions = sessions
    }
}

// MARK: - Client

public protocol SessionsServicing: Sendable {
    /// `GET /api/admin/sessions`
    func listSessions() async throws -> [QRSessionSummary]
    /// `POST /api/qr/create`
    func createSession(tableNumber: String?) async throws -> QRSessionCreated
}

public struct SessionsClient: SessionsServicing {
    private let api: AuthorizedAPIClient

    public init(
        baseURL: URL,
        tokenProvider: @escaping @Sendable () async throws -> String,
        urlSession: URLSession = .shared
    ) {
        api = AuthorizedAPIClient(baseURL: baseURL, tokenProvider: tokenProvider, urlSession: urlSession)
    }

    public func listSessions() async throws -> [QRSessionSummary] {
        let data = try await api.send(path: "api/admin/sessions", method: "GET", body: nil)
        return try api.jsonDecoder.decode(QRSessionListResponse.self, from: data).sessions
    }

    public func createSession(tableNumber: String?) async throws -> QRSessionCreated {
        let body = try api.jsonEncoder.encode(CreateQRSessionRequest(tableNumber: tableNumber))
        let data = try await api.send(path: "api/qr/create", method: "POST", body: body)
        return try api.jsonDecoder.decode(QRSessionCreated.self, from: data)
    }
}
