import SwiftUI
import CoreKit

@main
struct MunchPOSApp: App {
    // Composition root: the only place that resolves concrete configuration.
    // Feature modules receive their dependencies through initializers.
    private let configuration = AppConfig.load()

    var body: some Scene {
        WindowGroup {
            RootView(
                configuration: configuration,
                sessionStore: KeychainSessionStore()
            )
        }
    }
}
