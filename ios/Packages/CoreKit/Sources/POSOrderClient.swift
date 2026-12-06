import Foundation

// MARK: - Wire types (mirror backend POSOrder / MenuSelectionRequest)

/// One selected line for `POST /api/pos/order`.
/// `id` = menu item id (server looks up catalog price); `menuId` = the
/// client's unique line id (backend requires it non-empty); `qty` ≥ 1.
/// `modifiers` are modifier IDs — the server resolves names/prices.
public struct SelectedItemDTO: Codable, Sendable, Equatable {
    public let id: String
    public let menuId: String
    public let qty: Int
    public let toppings: [ToppingDTO]?
    public let modifiers: [String]?
    public let kitchenNote: String?

    enum CodingKeys: String, CodingKey {
        case id, menuId, qty, toppings, modifiers
        case kitchenNote = "kitchenNote"
    }

    public init(
        id: String, menuId: String, qty: Int,
        toppings: [ToppingDTO]? = nil, modifiers: [String]? = nil, kitchenNote: String? = nil
    ) {
        self.id = id
        self.menuId = menuId
        self.qty = qty
        self.toppings = toppings
        self.modifiers = modifiers
        self.kitchenNote = kitchenNote
    }
}

public struct POSOrderRequest: Codable, Sendable, Equatable {
    public let qrId: String
    public let selectedItems: [SelectedItemDTO]
    /// Client-generated UUID; a retried send cannot create a second order
    /// (backend `orders.idempotency_key` unique index, PR #55).
    public let idempotencyKey: String

    public init(qrId: String, selectedItems: [SelectedItemDTO], idempotencyKey: String) {
        self.qrId = qrId
        self.selectedItems = selectedItems
        self.idempotencyKey = idempotencyKey
    }
}

/// Response of `POST /api/pos/order` (snake_case). 201 = created,
/// 200 = idempotent replay of the same key.
public struct POSOrderResponse: Codable, Sendable, Equatable {
    public let id: String
    public let qrID: String
    public let items: [SessionOrderItem]
    public let total: Double
    public let status: String
    public let createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case qrID = "qr_id"
        case items
        case total
        case status
        case createdAt = "created_at"
    }

    public init(id: String, qrID: String, items: [SessionOrderItem], total: Double, status: String, createdAt: Int64) {
        self.id = id
        self.qrID = qrID
        self.items = items
        self.total = total
        self.status = status
        self.createdAt = createdAt
    }
}

// MARK: - Client

public protocol POSOrderServicing: Sendable {
    /// `POST /api/pos/order` — sends the idempotency key in BOTH the body and
    /// the Idempotency-Key header so any future backend-side header check
    /// matches too.
    func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse
}

public struct POSOrderClient: POSOrderServicing {
    private let api: AuthorizedAPIClient

    public init(
        baseURL: URL,
        tokenProvider: @escaping @Sendable () async throws -> String,
        urlSession: URLSession = .shared
    ) {
        api = AuthorizedAPIClient(baseURL: baseURL, tokenProvider: tokenProvider, urlSession: urlSession)
    }

    public func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse {
        let body = try api.jsonEncoder.encode(
            POSOrderRequest(qrId: qrId, selectedItems: items, idempotencyKey: idempotencyKey)
        )
        let data = try await api.send(
            path: "api/pos/order",
            method: "POST",
            body: body,
            extraHeaders: ["Idempotency-Key": idempotencyKey]
        )
        return try api.jsonDecoder.decode(POSOrderResponse.self, from: data)
    }
}
