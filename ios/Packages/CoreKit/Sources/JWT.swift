import Foundation

/// Minimal read-only JWT claim access. The client never verifies signatures —
/// the server signs and validates; we only read `exp` for session UX
/// (e.g. "your session is about to end" prompts).
public enum JWT {
    /// Returns the `exp` claim as a `Date`, or nil when absent/unparseable.
    public static func expiry(of token: String) -> Date? {
        guard let payload = payloadData(of: token) else { return nil }
        guard
            let claims = try? JSONDecoder().decode(Claims.self, from: payload)
        else { return nil }
        return claims.exp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    /// Returns the `user_id` claim, if present.
    public static func userID(of token: String) -> String? {
        guard let payload = payloadData(of: token) else { return nil }
        return (try? JSONDecoder().decode(Claims.self, from: payload))?.userID
    }

    private static func payloadData(of token: String) -> Data? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        return Data(base64URLEncoded: String(parts[1]))
    }

    private struct Claims: Decodable {
        let exp: Int?
        let userID: String?

        enum CodingKeys: String, CodingKey {
            case exp
            case userID = "user_id"
        }
    }
}

extension Data {
    /// JWT segments use unpadded base64url.
    init?(base64URLEncoded string: String) {
        var normalized = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.count % 4 != 0 {
            normalized += "="
        }
        self.init(base64Encoded: normalized)
    }
}
