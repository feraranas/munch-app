import Foundation

// MARK: - Wire types (mirror backend menu.go / handlers.go)

/// One line of the catalog, exactly as `GET /api/menu/items` returns it
/// (public shape: id, name, price, toppings?, modifier_groups?).
public struct MenuItemDTO: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let price: Double
    public let toppings: [ToppingDTO]?
    public let modifierGroups: [ModifierGroupDTO]?

    enum CodingKeys: String, CodingKey {
        case id, name, price, toppings
        case modifierGroups = "modifier_groups"
    }

    public init(
        id: String, name: String, price: Double,
        toppings: [ToppingDTO]? = nil, modifierGroups: [ModifierGroupDTO]? = nil
    ) {
        self.id = id
        self.name = name
        self.price = price
        self.toppings = toppings
        self.modifierGroups = modifierGroups
    }
}

public struct ToppingDTO: Codable, Sendable, Equatable {
    public let name: String
    public let price: Double

    public init(name: String, price: Double) {
        self.name = name
        self.price = price
    }
}

/// A forced/optional choice group attached to a menu item
/// (mirrors backend MenuModifierGroup + nested modifiers).
public struct ModifierGroupDTO: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let required: Bool
    public let minSelections: Int
    public let maxSelections: Int
    public let modifiers: [ModifierDTO]

    enum CodingKeys: String, CodingKey {
        case id, name, required
        case minSelections = "min_selections"
        case maxSelections = "max_selections"
        case modifiers
    }

    public init(id: String, name: String, required: Bool, minSelections: Int, maxSelections: Int, modifiers: [ModifierDTO]) {
        self.id = id
        self.name = name
        self.required = required
        self.minSelections = minSelections
        self.maxSelections = maxSelections
        self.modifiers = modifiers
    }
}

public struct ModifierDTO: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let price: Double

    public init(id: String, name: String, price: Double) {
        self.id = id
        self.name = name
        self.price = price
    }
}

// MARK: - Client

public protocol MenuServicing: Sendable {
    /// `GET /api/menu/items` — active catalog rows only.
    func listItems() async throws -> [MenuItemDTO]
}

/// `GET /api/menu/items` wraps the array in an "items" key.
public struct MenuItemListResponse: Codable, Sendable, Equatable {
    public let items: [MenuItemDTO]

    public init(items: [MenuItemDTO]) {
        self.items = items
    }
}

public struct MenuClient: MenuServicing {
    private let api: AuthorizedAPIClient

    public init(
        baseURL: URL,
        tokenProvider: @escaping @Sendable () async throws -> String,
        urlSession: URLSession = .shared
    ) {
        api = AuthorizedAPIClient(baseURL: baseURL, tokenProvider: tokenProvider, urlSession: urlSession)
    }

    public func listItems() async throws -> [MenuItemDTO] {
        let data = try await api.send(path: "api/menu/items", method: "GET", body: nil)
        return try api.jsonDecoder.decode(MenuItemListResponse.self, from: data).items
    }
}
