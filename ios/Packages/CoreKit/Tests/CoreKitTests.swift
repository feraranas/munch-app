import Testing
import Foundation
@testable import CoreKit

struct AppConfigTests {

    @Test func fallsBackToLocalBackendWhenKeysAreMissing() {
        let config = AppConfig.load(infoDictionary: nil)
        #expect(config == AppConfig(baseURL: AppConfig.defaultBaseURL))
        #expect(config.baseURL.port == 8080)
    }

    @Test func composesURLFromSchemeHostPort() {
        let config = AppConfig.load(infoDictionary: [
            "MunchAPIScheme": "https",
            "MunchAPIHost": "api.example.com",
            "MunchAPIPort": "8443",
        ])
        #expect(config.baseURL.absoluteString == "https://api.example.com:8443")
    }

    @Test func portIsOptional() {
        let config = AppConfig.load(infoDictionary: [
            "MunchAPIScheme": "https",
            "MunchAPIHost": "api.example.com",
        ])
        #expect(config.baseURL.absoluteString == "https://api.example.com")
    }

    @Test func invalidSchemeFallsBack() {
        let config = AppConfig.load(infoDictionary: [
            "MunchAPIScheme": "ftp",
            "MunchAPIHost": "api.example.com",
        ])
        #expect(config.baseURL == AppConfig.defaultBaseURL)
    }

    @Test func missingHostFallsBack() {
        let config = AppConfig.load(infoDictionary: [
            "MunchAPIScheme": "https",
        ])
        #expect(config.baseURL == AppConfig.defaultBaseURL)
    }
}

struct JWTTests {

    /// Builds a syntactically valid three-segment JWT with the given payload claims.
    private func makeToken(payload: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: payload)
        let encoded = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "header.\(encoded).signature"
    }

    @Test func readsExpiryClaim() {
        let exp: TimeInterval = 1_900_000_000 // 2030-03-15-ish, epoch seconds
        let token = makeToken(payload: ["user_id": "u1", "exp": Int(exp)])
        let date = JWT.expiry(of: token)
        #expect(date == Date(timeIntervalSince1970: exp))
    }

    @Test func readsUserIDClaim() {
        let token = makeToken(payload: ["user_id": "waiter-42", "exp": 1_900_000_000])
        #expect(JWT.userID(of: token) == "waiter-42")
    }

    @Test func malformedTokenReturnsNil() {
        #expect(JWT.expiry(of: "garbage") == nil)
        #expect(JWT.userID(of: "a.b") == nil)
    }
}
