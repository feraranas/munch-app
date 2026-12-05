import SwiftUI
import CoreKit
import AuthFeature
import TablesFeature

/// Composition root: resolves the stored session and flips between the
/// login flow and the tables home. This is the only file that knows how
/// concrete implementations are wired together.
struct RootView: View {
    private let configuration: AppConfig
    private let sessionStore: SessionStoring

    @State private var session: StaffSession?
    @State private var sessionNeedsRestore = true

    init(configuration: AppConfig, sessionStore: SessionStoring) {
        self.configuration = configuration
        self.sessionStore = sessionStore
    }

    var body: some View {
        Group {
            if let session {
                SessionsView(sessionsService: SessionsClient(
                    baseURL: configuration.baseURL,
                    tokenProvider: { session.token }
                ))
            } else {
                LoginView(
                    auth: AuthClient(baseURL: configuration.baseURL),
                    sessionStore: sessionStore
                ) {
                    // LoginView persisted the session; trigger a restore.
                    sessionNeedsRestore = true
                }
            }
        }
        .task(id: sessionNeedsRestore) {
            guard sessionNeedsRestore else { return }
            // Restore the persisted session (Keychain); a failed read is
            // treated as "no session" — login always remains reachable.
            session = (try? await sessionStore.load()) ?? nil
            sessionNeedsRestore = false
        }
    }
}
