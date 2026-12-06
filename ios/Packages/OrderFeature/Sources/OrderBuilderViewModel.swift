import Foundation
import CoreKit
import OfflineKit

/// State for the order-builder screen: cached menu + the lines being built.
/// The total shown is a LOCAL estimate only; the server always prices the
/// real order (`POST /api/pos/order` ignores client totals).
@MainActor
@Observable
public final class OrderBuilderViewModel {
    public private(set) var menu: [MenuItemDTO] = []
    public private(set) var lines: [SelectedLine] = []
    public private(set) var isRefreshingMenu = false
    public private(set) var isSending = false
    public var offlineNotice: String?
    public var rejectionMessage: String?
    /// Set after the order is on the server (via queue) — the view closes.
    public private(set) var sentOrder: POSOrderResponse?

    private let menuService: MenuServicing
    private let cache: MenuDiskCache
    private let queue: OrderSendQueue
    private let qrSessionID: String

    public init(
        qrSessionID: String,
        menuService: MenuServicing,
        cache: MenuDiskCache,
        queue: OrderSendQueue
    ) {
        self.qrSessionID = qrSessionID
        self.menuService = menuService
        self.cache = cache
        self.queue = queue
    }

    /// Loads the cached menu first (instant, offline-safe), then refreshes
    /// from the network when possible.
    public func loadMenu() async {
        if let cached = try? cache.load() {
            menu = cached
        }
        guard !isRefreshingMenu else { return }
        isRefreshingMenu = true
        defer { isRefreshingMenu = false }
        do {
            let fresh = try await menuService.listItems()
            menu = fresh
            try? cache.save(fresh)
            offlineNotice = nil
        } catch {
            if menu.isEmpty {
                offlineNotice = "No menu cached yet — connect to the restaurant Wi-Fi once."
            }
        }
    }

    // MARK: Building lines

    public func add(itemID: String) {
        // One line per menu item; repeated taps bump the qty (fat-target POS).
        if let index = lines.firstIndex(where: { $0.itemID == itemID }) {
            lines[index].qty += 1
        } else {
            lines.append(SelectedLine(itemID: itemID, qty: 1))
        }
    }

    public func increment(lineID: String) {
        guard let index = lines.firstIndex(where: { $0.lineID == lineID }) else { return }
        lines[index].qty += 1
    }

    public func decrement(lineID: String) {
        guard let index = lines.firstIndex(where: { $0.lineID == lineID }) else { return }
        if lines[index].qty > 1 {
            lines[index].qty -= 1
        } else {
            lines.remove(at: index)
        }
    }

    public var canSend: Bool {
        !lines.isEmpty && !isSending
    }

    /// Local estimate for the waiter's sanity check — the authoritative
    /// total comes from the server response.
    public var localEstimate: Double {
        let byID = Dictionary(uniqueKeysWithValues: menu.map { ($0.id, $0) })
        return lines.reduce(0.0) { sum, line in
            sum + (byID[line.itemID]?.price ?? 0) * Double(line.qty)
        }
    }

    // MARK: Sending

    /// Enqueues the order (stable idempotency key) and attempts an
    /// immediate flush. Offline → stays queued, notice shown, view stays.
    public func send() async {
        guard canSend else { return }
        isSending = true
        rejectionMessage = nil
        offlineNotice = nil
        defer { isSending = false }

        let pending = PendingOrder(qrSessionID: qrSessionID, lines: lines)
        do {
            _ = try await queue.enqueue(pending)
            let outcomes = try await queue.flush()
            switch outcomes[pending.id] {
            case .sent(let response):
                lines = []
                sentOrder = response
                Log.logger(category: "orders").info("order \(response.id, privacy: .public) sent for table \(self.qrSessionID, privacy: .public)")
            case .needsAuth:
                offlineNotice = "Session expired — sign in again. Your queued orders will send after that."
            case .offline:
                offlineNotice = "Offline — order queued. It sends automatically when the network returns."
            case let .rejected(status):
                rejectionMessage = "The kitchen system rejected this order (status \(status)). Remove unavailable items and try again."
            case nil:
                break
            }
        } catch {
            offlineNotice = "Couldn't save the order locally. Try again."
        }
    }
}
