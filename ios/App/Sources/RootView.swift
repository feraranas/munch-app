import SwiftUI
import CoreKit
import OfflineKit
import AuthFeature
import TablesFeature

/// Composition root: resolves the stored session and flips between the
/// login flow and the tables home. This is the only file that knows how
/// concrete implementations are wired together.
struct RootView: View {
    private let configuration: AppConfig
    private let sessionStore: SessionStoring
    private let supportDirectory: URL

    @State private var session: StaffSession?
    @State private var sessionNeedsRestore = true

    init(configuration: AppConfig, sessionStore: SessionStoring) {
        self.configuration = configuration
        self.sessionStore = sessionStore
        supportDirectory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("munch", isDirectory: true)
    }

    var body: some View {
        Group {
            if session != nil {
                authenticatedHome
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

    @ViewBuilder
    private var authenticatedHome: some View {
        let active = session!
        SessionsView(
            sessionsService: SessionsClient(
                baseURL: configuration.baseURL,
                tokenProvider: { active.token }
            ),
            menuService: MenuClient(
                baseURL: configuration.baseURL,
                tokenProvider: { active.token }
            ),
            menuCache: MenuDiskCache(directory: supportDirectory.appendingPathComponent("menu")),
            orderQueue: OrderSendQueue(
                store: OrderDiskQueue(directory: supportDirectory.appendingPathComponent("orders")),
                sender: POSOrderClient(
                    baseURL: configuration.baseURL,
                    tokenProvider: { active.token }
                )
            ),
            onSignOut: {
                session = nil
                Task { try? await sessionStore.clear() }
            }
        )
    }
}
