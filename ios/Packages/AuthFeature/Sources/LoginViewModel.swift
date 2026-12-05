import SwiftUI
import CoreKit

/// Login state machine for the staff/restaurant credentials flow.
@MainActor
@Observable
public final class LoginViewModel {
    public var username = ""
    public var password = ""
    public private(set) var isSubmitting = false
    public private(set) var errorMessage: String?

    private let auth: AuthServicing
    private let sessionStore: SessionStoring
    private let onLogin: @MainActor () -> Void

    public init(
        auth: AuthServicing,
        sessionStore: SessionStoring,
        onLogin: @escaping @MainActor () -> Void
    ) {
        self.auth = auth
        self.sessionStore = sessionStore
        self.onLogin = onLogin
    }

    public func submit() async {
        guard !isSubmitting else { return }
        guard !username.isEmpty, !password.isEmpty else {
            errorMessage = "Enter your username and password."
            return
        }
        isSubmitting = true
        errorMessage = nil
        do {
            let session = try await auth.login(username: username, password: password)
            try await sessionStore.save(session)
            Log.logger(category: "auth").info("staff login succeeded")
            onLogin()
        } catch {
            errorMessage = Self.message(for: error)
            Log.logger(category: "auth").error("staff login failed: \(error, privacy: .public)")
        }
        isSubmitting = false
    }

    static func message(for error: Error) -> String {
        if let authError = error as? AuthError {
            switch authError {
            case .rejected(let status) where status == 401:
                return "Invalid credentials."
            case .rejected(let status):
                return "Login failed (status \(status))."
            case .invalidResponse:
                return "Unexpected response from the server."
            }
        }
        return "Network problem — check the restaurant's connection and try again."
    }
}
