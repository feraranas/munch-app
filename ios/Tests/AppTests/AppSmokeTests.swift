import Testing
import CoreKit

/// Verifies the app compiles and its composition root resolves a sane
/// configuration. Deeper behavior lives in CoreKitTests.
struct AppSmokeTests {

    @Test func appConfigurationResolvesToAValidURL() {
        let configuration = AppConfig.load()
        #expect(configuration.baseURL.scheme != nil)
        #expect(!configuration.baseURL.absoluteString.isEmpty)
    }
}
