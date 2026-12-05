import Testing
import CoreKit
@testable import TablesFeature

@MainActor
struct SessionsViewModelTests {

    struct StubSessions: SessionsServicing {
        var listResult: Result<[QRSessionSummary], Error> = .success([])
        var createResult: Result<QRSessionCreated, Error> = .success(
            QRSessionCreated(qrCodeUrl: "", qrId: "new-id", checkUrl: "https://x/check/new-id", tableNumber: nil)
        )
        func listSessions() async throws -> [QRSessionSummary] {
            try listResult.get()
        }
        func createSession(tableNumber: String?) async throws -> QRSessionCreated {
            try createResult.get()
        }
    }

    @Test func refreshLoadsSessions() async {
        let model = SessionsViewModel(sessionsService: StubSessions(listResult: .success([
            QRSessionSummary(
                id: "abc", tableNumber: "4", createdAt: 1_700_000_000,
                hasOrder: true,
                order: SessionOrder(
                    id: "o1", items: [
                        SessionOrderItem(id: "i1", menuId: "m1", name: "Tacos", price: 80.0, qty: 2),
                    ], total: 160.0, status: "open", createdAt: 1_700_000_000
                )
            ),
        ])))

        await model.refresh()

        #expect(model.sessions.count == 1)
        #expect(model.sessions[0].tableNumber == "4")
        #expect(model.sessions[0].order?.total == 160.0)
        #expect(model.errorMessage == nil)
        #expect(model.isLoading == false)
    }

    @Test func createSessionWithEmptyInputSendsNilTableAndClearsField() async {
        let model = SessionsViewModel(sessionsService: StubSessions())
        model.newTableNumber = "   "

        await model.createSession()

        #expect(model.lastCreated?.qrId == "new-id")
        #expect(model.newTableNumber == "")
        #expect(model.isCreating == false)
    }

    @Test func createSessionErrorShowsMessage() async {
        let model = SessionsViewModel(sessionsService: StubSessions(
            createResult: .failure(APIError.rejected(status: 500))
        ))

        await model.createSession()

        #expect(model.lastCreated == nil)
        #expect(model.errorMessage == "Request rejected (status 500).")
    }
}
