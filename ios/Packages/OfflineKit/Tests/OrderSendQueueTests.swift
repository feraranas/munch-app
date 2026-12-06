import Testing
import Foundation
import CoreKit
@testable import OfflineKit

/// The whole suite runs with no network and no real user directories:
/// injected temp dirs + stubbed senders.
struct OrderSendQueueTests {

    /// Thread-safe capture box for stub closures (Swift 6 Sendable rules).
    final class Capture: @unchecked Sendable {
        private var values: [String] = []
        func append(_ value: String) {
            values.append(value)
        }
        func first() -> String? {
            values.first
        }
        func count() -> Int {
            values.count
        }
    }

    private func tempDir(_ name: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("offlinekit-tests-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSender(
        result: @escaping @Sendable (String, [SelectedItemDTO], String) async throws -> POSOrderResponse
    ) -> POSOrderServicing {
        struct Stub: POSOrderServicing {
            let result: @Sendable (String, [SelectedItemDTO], String) async throws -> POSOrderResponse
            func createOrder(qrId: String, items: [SelectedItemDTO], idempotencyKey: String) async throws -> POSOrderResponse {
                try await result(qrId, items, idempotencyKey)
            }
        }
        return Stub(result: result)
    }

    private func makeOrder(qr: String = "qr-1") -> PendingOrder {
        PendingOrder(qrSessionID: qr, lines: [SelectedLine(itemID: "tacos_pastor", qty: 2)])
    }

    private func okResponse(_ idempotencyKey: String) -> POSOrderResponse {
        POSOrderResponse(id: "srv-" + idempotencyKey, qrID: "qr-1", items: [], total: 25.98, status: "open", createdAt: 1_700_000_000)
    }

    @Test func enqueuePersistsAcrossStoreInstances() async throws {
        let dir = tempDir("persist")
        let store = OrderDiskQueue(directory: dir)
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, key in okResponse(key) }
        )
        let order = makeOrder()
        _ = try await queue.enqueue(order)

        // A new queue over the same directory must see the pending order
        // (survives app restarts — the whole point of the queue).
        let reloaded = OrderSendQueue(
            store: OrderDiskQueue(directory: dir),
            sender: makeSender { _, _, _ in okResponse("x") }
        )
        let outstanding = try await reloaded.outstanding()
        #expect(outstanding.count == 1)
        #expect(outstanding[0].id == order.id)
        #expect(outstanding[0].canRetry)
    }

    @Test func flushSuccessMarksSentWithStableIdempotencyKey() async throws {
        let keys = Capture()
        let store = InMemoryOrderQueue()
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, key in
                keys.append(key)
                return okResponse(key)
            }
        )
        let order = makeOrder()
        _ = try await queue.enqueue(order)

        let outcomes = try await queue.flush()
        let all = await store.loadAll()

        #expect(outcomes[order.id] == .sent(okResponse(all[0].id.uuidString)))
        #expect(all[0].status == .sent)
        #expect(all[0].sentOrderID == "srv-" + all[0].id.uuidString)
        #expect(keys.first() == all[0].id.uuidString, "the idempotency key on the wire is the stable order id")
    }

    @Test func flushOfflineKeepsOrderPendingForRetry() async throws {
        let store = InMemoryOrderQueue()
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, _ in
                throw URLError(.notConnectedToInternet)
            }
        )
        _ = try await queue.enqueue(makeOrder())

        let outcomes = try await queue.flush()
        let all = await store.loadAll()

        #expect(outcomes.values.first == .offline)
        #expect(all[0].status == .pending)
        #expect(all[0].canRetry)
    }

    @Test func flushRejectionMarksFailedNotPending() async throws {
        let store = InMemoryOrderQueue()
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, _ in
                throw APIError.rejected(status: 400)
            }
        )
        _ = try await queue.enqueue(makeOrder())

        let outcomes = try await queue.flush()
        let all = await store.loadAll()

        #expect(outcomes.values.first == .rejected(status: 400))
        #expect(all[0].status == .failed)
        #expect(all[0].canRetry == false)
        #expect(all[0].failureMessage?.contains("400") == true)
    }

    /// Auth expiry mid-flush is NOT the order's fault: the order stays
    /// queued (unlike a validation rejection) and can send after re-auth.
    @Test func flushAuthExpiryKeepsOrderQueued() async throws {
        let store = InMemoryOrderQueue()
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, _ in
                throw APIError.rejected(status: 401)
            }
        )
        _ = try await queue.enqueue(makeOrder())

        let outcomes = try await queue.flush()
        let all = await store.loadAll()

        #expect(outcomes.values.first == .needsAuth)
        #expect(all[0].status == .pending)
        #expect(all[0].canRetry == true)
        #expect(all[0].failureMessage == nil)
    }

    /// A retried send with the same key that the server already processed
    /// comes back as an idempotent replay (200) and must count as SENT.
    @Test func flushIdempotentReplayCountsAsSent() async throws {
        let store = InMemoryOrderQueue()
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, key in
                okResponse(key) // 200 replay shape decodes to the same DTO
            }
        )
        _ = try await queue.enqueue(makeOrder())

        _ = try await queue.flush()
        let all = await store.loadAll()
        #expect(all[0].status == .sent)
    }

    @Test func flushOnlyAttemptsRetryableOrders() async throws {
        let wireCalls = Capture()
        var alreadySent = makeOrder()
        alreadySent.markSent(okResponse("x"))
        var failedOrder = makeOrder(qr: "qr-2")
        failedOrder.markRejected(status: 500)

        let store = InMemoryOrderQueue(initial: [alreadySent, failedOrder, makeOrder()])
        let queue = OrderSendQueue(
            store: store,
            sender: makeSender { _, _, key in
                wireCalls.append(key)
                return okResponse(key)
            }
        )

        let outcomes = try await queue.flush()
        let all = await store.loadAll()

        #expect(wireCalls.count() == 1, "only the pending order should hit the wire")
        #expect(outcomes.count == 1)
        #expect(all[0].status == .sent, "already-sent order untouched")
        #expect(all[1].status == .failed, "failed order untouched (no silent retry)")
    }
}

struct MenuDiskCacheTests {

    @Test func roundTripsAndHandlesEmpty() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("menucache-\(UUID().uuidString)")
        let cache = MenuDiskCache(directory: dir)

        #expect(try cache.load() == nil)

        let items = [
            MenuItemDTO(id: "tacos_pastor", name: "Tacos al Pastor (3)", price: 12.99, toppings: [
                ToppingDTO(name: "Extra Piña", price: 1.50),
            ]),
            MenuItemDTO(id: "agua", name: "Agua de Horchata", price: 5),
        ]
        try cache.save(items)
        #expect(try cache.load() == items)

        try cache.clear()
        #expect(try cache.load() == nil)
    }
}
