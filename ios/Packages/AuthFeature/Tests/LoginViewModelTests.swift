import Testing
import CoreKit
@testable import AuthFeature

@MainActor
struct LoginViewModelTests {

    struct MockAuth: AuthServicing {
        var result: Result<StaffSession, Error>
        func login(username: String, password: String) async throws -> StaffSession {
            try result.get()
        }
    }

    @Test func successfulLoginPersistsSessionAndSignalsRoot() async throws {
        let store = InMemorySessionStore()
        var didLogin = false
        let model = LoginViewModel(
            auth: MockAuth(result: .success(StaffSession(
                token: "jwt", username: "marta", role: "staff", expiresAt: nil
            ))),
            sessionStore: store,
            onLogin: { didLogin = true }
        )
        model.username = "marta"
        model.password = "secret"

        await model.submit()

        #expect(didLogin)
        #expect(model.errorMessage == nil)
        #expect(model.isSubmitting == false)
        let stored = try await store.load()
        #expect(stored?.token == "jwt")
    }

    @Test func invalidCredentialsShowErrorAndDoNotPersist() async throws {
        let store = InMemorySessionStore()
        let model = LoginViewModel(
            auth: MockAuth(result: .failure(AuthError.rejected(status: 401))),
            sessionStore: store,
            onLogin: {}
        )
        model.username = "marta"
        model.password = "wrong"

        await model.submit()

        #expect(model.errorMessage == "Invalid credentials.")
        let stored = try await store.load()
        #expect(stored == nil)
    }

    @Test func emptyFieldsAreRejectedWithoutNetworkCall() async throws {
        let store = InMemorySessionStore()
        let model = LoginViewModel(
            auth: MockAuth(result: .failure(AuthError.invalidResponse)),
            sessionStore: store,
            onLogin: {}
        )

        await model.submit()

        #expect(model.errorMessage == "Enter your username and password.")
        let stored = try await store.load()
        #expect(stored == nil)
    }
}
