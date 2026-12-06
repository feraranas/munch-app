import Foundation
import CoreKit

/// One queued order: built locally, sent when the network allows.
/// `idempotencyKey` is generated ONCE at build time and is stable across
/// every retry (backend `orders.idempotency_key`, PR #55) — a retried send
/// can never create a second order.
public struct PendingOrder: Codable, Sendable, Equatable, Identifiable {
    /// Stable id AND the backend idempotency key.
    public let id: UUID
    public let qrSessionID: String
    public let lines: [SelectedLine]
    /// Server-side state machine: pending → sending → sent | failed.
    public private(set) var status: Status
    public private(set) var sentOrderID: String?
    public private(set) var failureMessage: String?

    public enum Status: String, Codable, Sendable {
        case pending
        case sending
        case sent
        /// Rejected by the server (validation etc.) — retrying won't help;
        /// the waiter must rebuild the order.
        case failed
    }

    /// Queue-internal state transitions (OrderSendQueue drives these).
    mutating func markSent(_ response: POSOrderResponse) {
        status = .sent
        sentOrderID = response.id
    }

    mutating func markOffline() {
        status = .pending // keep for the next flush
    }

    mutating func markRejected(status: Int) {
        self.status = .failed
        failureMessage = "Rejected by server (status \(status))."
    }

    public init(qrSessionID: String, lines: [SelectedLine], id: UUID = UUID()) {
        self.id = id
        self.qrSessionID = qrSessionID
        self.lines = lines
        status = .pending
    }

    enum CodingKeys: String, CodingKey {
        case id
        case qrSessionID = "qr_session_id"
        case lines
        case status
        case sentOrderID = "sent_order_id"
        case failureMessage = "failure_message"
    }

    var canRetry: Bool { status == .pending }
}

/// One order line as built by the waiter. `itemID` = menu item id
/// (server-priced); `lineID` = the client's unique id for the line.
/// `modifierIDs` are catalog modifier choices; `kitchenNote` is the
/// free-text instruction sent to the kitchen.
public struct SelectedLine: Codable, Sendable, Equatable, Identifiable {
    public let itemID: String
    public let lineID: String
    public var qty: Int
    public var modifierIDs: [String]
    public var kitchenNote: String

    public init(
        itemID: String, lineID: String = UUID().uuidString, qty: Int,
        modifierIDs: [String] = [], kitchenNote: String = ""
    ) {
        self.itemID = itemID
        self.lineID = lineID
        self.qty = qty
        self.modifierIDs = modifierIDs
        self.kitchenNote = kitchenNote
    }

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case lineID = "line_id"
        case qty
        case modifierIDs = "modifier_ids"
        case kitchenNote = "kitchen_note"
    }

    /// Forward-compatible decode: lines written before A1 lack
    /// modifier_ids/kitchen_note — default them instead of failing the
    /// whole queue file (an undecodable queue must never block a shift).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try container.decode(String.self, forKey: .itemID)
        lineID = try container.decode(String.self, forKey: .lineID)
        qty = try container.decode(Int.self, forKey: .qty)
        modifierIDs = try container.decodeIfPresent([String].self, forKey: .modifierIDs) ?? []
        kitchenNote = try container.decodeIfPresent(String.self, forKey: .kitchenNote) ?? ""
    }

    /// `Identifiable` for SwiftUI lists — the line id is unique per order.
    public var id: String { lineID }

    var asDTO: SelectedItemDTO {
        SelectedItemDTO(
            id: itemID,
            menuId: lineID,
            qty: qty,
            modifiers: modifierIDs.isEmpty ? nil : modifierIDs,
            kitchenNote: kitchenNote.isEmpty ? nil : kitchenNote
        )
    }
}

/// Failure classification for the flush loop.
public enum OrderSendOutcome: Sendable, Equatable {
    case sent(POSOrderResponse)
    /// Transport-level problem (offline, timeout) — safe to retry later.
    case offline
    /// Auth expired mid-queue — the order stays queued; the waiter signs
    /// in again and the next flush sends it.
    case needsAuth
    /// Server said no (validation, 4xx/5xx) — retrying won't help.
    case rejected(status: Int)
}

public protocol OrderSendQueueStoring: Sendable {
    func loadAll() async throws -> [PendingOrder]
    func saveAll(_ orders: [PendingOrder]) async throws
}

/// File-backed queue (one JSON file, atomic writes). In-memory twin for
/// tests/previews. Simple by design: queue volume is tiny (a shift's worth
/// of orders); swap for a real DB only if it ever earns it.
public struct OrderDiskQueue: OrderSendQueueStoring {
    private let directory: URL
    private let fileURL: URL

    public init(directory: URL) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("order-queue.json")
    }

    public func loadAll() async throws -> [PendingOrder] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([PendingOrder].self, from: data)
    }

    public func saveAll(_ orders: [PendingOrder]) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(orders)
        try data.write(to: fileURL, options: .atomic)
    }
}

public actor InMemoryOrderQueue: OrderSendQueueStoring {
    private var orders: [PendingOrder]

    public init(initial: [PendingOrder] = []) {
        orders = initial
    }

    public func loadAll() -> [PendingOrder] { orders }
    public func saveAll(_ all: [PendingOrder]) { orders = all }
}

/// The flush engine: drains the queue through `POSOrderServicing`, updating
/// statuses by outcome. Not tied to any UI.
public struct OrderSendQueue: Sendable {
    private let store: OrderSendQueueStoring
    private let sender: POSOrderServicing
    private let logger = Log.logger(category: "order-queue")

    public init(store: OrderSendQueueStoring, sender: POSOrderServicing) {
        self.store = store
        self.sender = sender
    }

    /// Adds a freshly built order. Returns its stable idempotency key.
    @discardableResult
    public func enqueue(_ order: PendingOrder) async throws -> UUID {
        var all = try await store.loadAll()
        all.append(order)
        try await store.saveAll(all)
        logger.info("queued order \(order.id, privacy: .public) for table \(order.qrSessionID, privacy: .public)")
        return order.id
    }

    /// Attempts every retryable order. Returns the per-order outcomes
    /// (identified by order id) so callers can update the UI.
    @discardableResult
    public func flush() async throws -> [UUID: OrderSendOutcome] {
        var all = try await store.loadAll()
        var outcomes: [UUID: OrderSendOutcome] = [:]

        for index in all.indices where all[index].canRetry {
            let order = all[index]
            let outcome = await attempt(order)
            outcomes[order.id] = outcome
            switch outcome {
            case let .sent(response):
                all[index].markSent(response)
            case .offline:
                all[index].markOffline()
            case .needsAuth:
                all[index].markOffline()
                logger.warning("order \(order.id, privacy: .public) held: session expired")
            case let .rejected(status):
                all[index].markRejected(status: status)
                logger.error("order \(order.id, privacy: .public) rejected: status \(status)")
            }
        }

        try await store.saveAll(all)
        return outcomes
    }

    private func attempt(_ order: PendingOrder) async -> OrderSendOutcome {
        do {
            let response = try await sender.createOrder(
                qrId: order.qrSessionID,
                items: order.lines.map { $0.asDTO },
                idempotencyKey: order.id.uuidString
            )
            return .sent(response)
        } catch let error as APIError {
            switch error {
            case .rejected(let status) where status == 401:
                // Auth expiry is not the order's fault — never mark it failed.
                return .needsAuth
            case let .rejected(status):
                return .rejected(status: status)
            case .invalidResponse:
                // Broken response — treat like offline; a replay with the
                // same key will resolve the ambiguity safely.
                return .offline
            }
        } catch {
            // URLError & friends → transport problem, retry later.
            return .offline
        }
    }

    /// Orders the UI should show as not-yet-on-the-server.
    public func outstanding() async throws -> [PendingOrder] {
        try await store.loadAll().filter { $0.status == .pending || $0.status == .failed }
    }
}
