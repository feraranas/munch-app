import Testing
import Foundation
import CoreKit
import OfflineKit
@testable import OrderFeature

@MainActor
struct OrderBuilderViewModelTests {

    struct StubMenu: MenuServicing {
        var result: Result<[MenuItemDTO], Error> = .success([
            MenuItemDTO(id: "tacos_pastor", name: "Tacos al Pastor (3)", price: 12.99),
            MenuItemDTO(id: "agua", name: "Agua de Horchata", price: 5),
        ])
        func listItems() async throws -> [MenuItemDTO] {
            try result.get()
        }
    }

    struct StubPOS: POSOrderServicing {
        var result: Result<POSOrderResponse, Error> = .success(
            POSOrderResponse(id: "srv-1", qrID: "qr-1", items: [], total: 25.98, status: "open", createdAt: 1_700_000_000)
        )
        func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse {
            try result.get()
        }
    }

    private func makeViewModel(
        menu: StubMenu = StubMenu(),
        pos: StubPOS = StubPOS(),
        store: OrderSendQueueStoring = InMemoryOrderQueue()
    ) -> OrderBuilderViewModel {
        OrderBuilderViewModel(
            qrSessionID: "qr-1",
            menuService: menu,
            cache: MenuDiskCache(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ofvm-\(UUID().uuidString)")),
            queue: OrderSendQueue(store: store, sender: pos)
        )
    }

    @Test func loadMenuPopulatesFromNetworkAndCaches() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ofvm-\(UUID().uuidString)")
        let cache = MenuDiskCache(directory: dir)
        let model = OrderBuilderViewModel(
            qrSessionID: "qr-1",
            menuService: StubMenu(),
            cache: cache,
            queue: OrderSendQueue(store: InMemoryOrderQueue(), sender: StubPOS())
        )

        await model.loadMenu()

        #expect(model.menu.count == 2)
        #expect(model.offlineNotice == nil)
        #expect(try cache.load()?.count == 2)
    }

    @Test func loadMenuFallsBackToCacheWhenOffline() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ofvm-\(UUID().uuidString)")
        let cache = MenuDiskCache(directory: dir)
        try cache.save([MenuItemDTO(id: "tacos_pastor", name: "Tacos al Pastor (3)", price: 12.99)])

        let model = OrderBuilderViewModel(
            qrSessionID: "qr-1",
            menuService: StubMenu(result: .failure(URLError(.notConnectedToInternet))),
            cache: cache,
            queue: OrderSendQueue(store: InMemoryOrderQueue(), sender: StubPOS())
        )

        await model.loadMenu()

        #expect(model.menu.count == 1, "cached menu must be shown offline")
        #expect(model.offlineNotice == nil, "cached menu means the waiter can still work")
    }

    @Test func repeatedTapsBumpQuantity() async {
        let model = makeViewModel()
        await model.loadMenu()

        model.add(itemID: "tacos_pastor")
        model.add(itemID: "tacos_pastor")

        #expect(model.lines.count == 1)
        #expect(model.lines[0].qty == 2)
        #expect(model.localEstimate == 25.98)
    }

    @Test func decrementToZeroRemovesLine() async {
        let model = makeViewModel()
        await model.loadMenu()
        model.add(itemID: "agua")

        model.decrement(lineID: model.lines[0].lineID)
        #expect(model.lines.isEmpty)
    }

    @Test func sendSuccessClearsLinesAndSetsSentOrder() async throws {
        let store = InMemoryOrderQueue()
        let model = makeViewModel(store: store)
        await model.loadMenu()
        model.add(itemID: "tacos_pastor")

        await model.send()

        #expect(model.sentOrder?.id == "srv-1")
        #expect(model.lines.isEmpty)
        #expect(model.rejectionMessage == nil)
        let all = await store.loadAll()
        #expect(all[0].status == .sent)
    }

    @Test func sendOfflineKeepsLinesAndQueuesOrder() async throws {
        let store = InMemoryOrderQueue()
        let model = makeViewModel(
            pos: StubPOS(result: .failure(URLError(.notConnectedToInternet))),
            store: store
        )
        await model.loadMenu()
        model.add(itemID: "tacos_pastor")

        await model.send()

        #expect(model.sentOrder == nil, "view must stay open so the waiter sees the notice")
        #expect(model.lines.isEmpty == false)
        #expect(model.offlineNotice?.contains("queued") == true)
        let all = await store.loadAll()
        #expect(all[0].status == .pending, "queued for the next flush")
    }

    @Test func sendRejectionSurfacesMessageAndMarksFailed() async throws {
        let store = InMemoryOrderQueue()
        let model = makeViewModel(
            pos: StubPOS(result: .failure(APIError.rejected(status: 400))),
            store: store
        )
        await model.loadMenu()
        model.add(itemID: "tacos_pastor")

        await model.send()

        #expect(model.rejectionMessage?.contains("rejected") == true)
        #expect(model.sentOrder == nil)
        let all = await store.loadAll()
        #expect(all[0].status == .failed)
    }

    // MARK: A1 forced choices

    /// An item with a required group opens the picker instead of landing
    /// directly; confirming completes the line with the chosen modifiers.
    @Test func forcedChoiceFlow() async {
        var menu = StubMenu().result
        if case .success(let items) = menu {
            menu = .success(items + [MenuItemDTO(
                id: "burrito_pollo", name: "Burrito de Pollo", price: 13.99,
                modifierGroups: [ModifierGroupDTO(
                    id: "termino", name: "Término", required: true,
                    minSelections: 1, maxSelections: 1,
                    modifiers: [
                        ModifierDTO(id: "medio", name: "Medio", price: 0),
                        ModifierDTO(id: "bien", name: "Bien hecha", price: 0),
                    ]
                )]
            )])
        }
        let model = makeViewModel(menu: StubMenu(result: menu))
        await model.loadMenu()

        model.tap(itemID: "burrito_pollo")

        #expect(model.pendingForcedChoices != nil, "required group opens the picker")
        #expect(model.activeForcedGroup?.id == "termino")

        guard let bien = model.activeForcedGroup?.modifiers.first(where: { $0.id == "bien" }) else {
            Issue.record("termino modifiers missing")
            return
        }
        model.toggleForcedChoice(bien)
        #expect(model.pendingForcedChoices?.canConfirm(activeGroup: model.activeForcedGroup) == true)
        model.confirmForcedGroup()

        #expect(model.pendingForcedChoices == nil, "line completed")
        #expect(model.lines.count == 1)
        #expect(model.lines[0].modifierIDs == ["bien"])
        #expect(model.localEstimate == 13.99, "free modifier adds nothing")
    }

    /// An item with no required groups lands directly (no picker).
    @Test func optionalOnlyItemLandsDirectly() async {
        let model = makeViewModel()
        await model.loadMenu()

        model.tap(itemID: "tacos_pastor")

        #expect(model.pendingForcedChoices == nil)
        #expect(model.lines.count == 1)
        #expect(model.lines[0].modifierIDs.isEmpty)
    }

    /// Modifier prices count in the local estimate.
    @Test func estimateIncludesModifierPrices() async {
        var menu = StubMenu().result
        if case .success(let items) = menu {
            menu = .success(items + [MenuItemDTO(
                id: "burrito_pollo", name: "Burrito de Pollo", price: 13.99,
                modifierGroups: [ModifierGroupDTO(
                    id: "termino", name: "Término", required: true,
                    minSelections: 1, maxSelections: 1,
                    modifiers: [ModifierDTO(id: "bien", name: "Bien hecha", price: 0),
                                ModifierDTO(id: "con_tocino", name: "Con tocino", price: 2.50)]
                )]
            )])
        }
        let model = makeViewModel(menu: StubMenu(result: menu))
        await model.loadMenu()

        model.tap(itemID: "burrito_pollo")
        guard let tocino = model.activeForcedGroup?.modifiers.first(where: { $0.id == "con_tocino" }) else {
            Issue.record("modifiers missing")
            return
        }
        model.toggleForcedChoice(tocino)
        model.confirmForcedGroup()

        #expect(abs(model.localEstimate - 16.49) < 0.001, "item + paid modifier")
    }

    /// Kitchen notes ride on the line.
    @Test func setKitchenNote() async {
        let model = makeViewModel()
        await model.loadMenu()
        model.add(itemID: "tacos_pastor")

        model.setKitchenNote("sin cebolla", lineID: model.lines[0].lineID)

        #expect(model.lines[0].kitchenNote == "sin cebolla")
    }
}
