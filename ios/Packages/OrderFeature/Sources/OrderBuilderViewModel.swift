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

    /// Missing forced groups for an item, given already-chosen modifier IDs.
    func missingRequiredGroups(for item: MenuItemDTO, chosen: [String]) -> [ModifierGroupDTO] {
        let chosenSet = Set(chosen)
        return (item.modifierGroups ?? []).filter { group in
            guard group.required else { return false }
            let count = group.modifiers.filter { chosenSet.contains($0.id) }.count
            return count < max(1, group.minSelections)
        }
    }

    /// Tap on a menu item: forced groups first (picker sheet), then the
    /// line lands with its choices. Optional-only items go straight in.
    public func tap(itemID: String) {
        guard let item = menu.first(where: { $0.id == itemID }) else { return }
        let missing = missingRequiredGroups(for: item, chosen: [])
        if let first = missing.first {
            pendingForcedChoices = ForcedChoicesState(item: item, remaining: Array(missing.dropFirst()), chosen: [])
            activeForcedGroup = first
        } else {
            add(itemID: itemID)
        }
    }

    /// State machine for the forced-choice sheet.
    public struct ForcedChoicesState: Equatable {
        public let item: MenuItemDTO
        public let remaining: [ModifierGroupDTO]
        public var chosen: [ModifierDTO]

        /// The line is complete when every remaining group is satisfied.
        public var isComplete: Bool { remaining.isEmpty }

        /// Can the waiter confirm the active group? (min selections met)
        public func canConfirm(activeGroup: ModifierGroupDTO?) -> Bool {
            guard let group = activeGroup else { return false }
            let count = chosen.filter { chosenMod in
                group.modifiers.contains(where: { $0.id == chosenMod.id })
            }.count
            return count >= max(1, group.minSelections)
        }
    }

    public private(set) var pendingForcedChoices: ForcedChoicesState?
    public private(set) var activeForcedGroup: ModifierGroupDTO?

    public func toggleForcedChoice(_ modifier: ModifierDTO) {
        guard let state = pendingForcedChoices, let group = activeForcedGroup else { return }
        var chosen = state.chosen
        if let index = chosen.firstIndex(where: { $0.id == modifier.id }) {
            chosen.remove(at: index)
        } else if group.maxSelections == 0 || chosen.count < group.maxSelections {
            chosen.append(modifier)
        }
        pendingForcedChoices = ForcedChoicesState(
            item: state.item, remaining: state.remaining, chosen: chosen
        )
    }

    /// Confirms the current group; advances to the next forced group or
    /// completes the line.
    public func confirmForcedGroup() {
        guard let state = pendingForcedChoices, let group = activeForcedGroup else { return }
        let count = state.chosen.filter { group.modifiers.contains($0) }.count
        guard count >= max(1, group.minSelections) else { return }

        var remaining = state.remaining
        if let next = remaining.first {
            activeForcedGroup = next
            remaining.removeFirst()
            pendingForcedChoices = ForcedChoicesState(
                item: state.item, remaining: remaining, chosen: state.chosen
            )
        } else {
            let item = state.item
            let modifierIDs = state.chosen.map { $0.id }
            pendingForcedChoices = nil
            activeForcedGroup = nil
            add(itemID: item.id, modifierIDs: modifierIDs)
        }
    }

    public func cancelForcedChoices() {
        pendingForcedChoices = nil
        activeForcedGroup = nil
    }

    public func add(itemID: String, modifierIDs: [String] = []) {
        // One line per menu item + modifier combo; repeated taps bump the
        // qty (fat-target POS).
        if let index = lines.firstIndex(where: { $0.itemID == itemID && $0.modifierIDs == modifierIDs }) {
            lines[index].qty += 1
        } else {
            lines.append(SelectedLine(itemID: itemID, qty: 1, modifierIDs: modifierIDs))
        }
    }

    public func setKitchenNote(_ note: String, lineID: String) {
        guard let index = lines.firstIndex(where: { $0.lineID == lineID }) else { return }
        lines[index].kitchenNote = note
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
        let modByID = Dictionary(
            uniqueKeysWithValues: menu.flatMap { $0.modifierGroups ?? [] }.flatMap { $0.modifiers }
                .map { ($0.id, $0) }
        )
        return lines.reduce(0.0) { sum, line in
            let itemPrice = byID[line.itemID]?.price ?? 0
            let modsPrice = line.modifierIDs.reduce(0.0) { $0 + (modByID[$1]?.price ?? 0) }
            return sum + (itemPrice + modsPrice) * Double(line.qty)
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
