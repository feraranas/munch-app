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
}
