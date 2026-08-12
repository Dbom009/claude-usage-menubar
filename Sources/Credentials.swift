import Foundation
import Security

/// The Claude Code subscription credential, read from the login Keychain.
///
/// Confirmed empirically (Step 1a): a generic password under service
/// `Claude Code-credentials` whose value is JSON —
/// `{ claudeAiOauth: { accessToken, refreshToken, expiresAt, refreshTokenExpiresAt,
///    scopes, subscriptionType, rateLimitTier }, organizationUuid }`
/// with `expiresAt` in **milliseconds** since the epoch.
struct ClaudeCredential {
    let accessToken: String
    let expiresAt: Date?
    let organizationUUID: String?

    /// Claude Code owns refresh; we only read. A token that has already lapsed
    /// is worth reporting as `authStale` without spending a request on it.
    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }
}

enum CredentialError: LocalizedError {
    case notFound
    case keychain(OSStatus)
    case malformed

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "No Claude Code credential in the Keychain — sign in with Claude Code first."
        case .keychain(let status):
            let msg = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "Keychain read failed: \(msg)"
        case .malformed:
            return "Keychain credential is not in the expected format."
        }
    }
}

enum CredentialStore {
    static let service = "Claude Code-credentials"

    /// Read fresh on **every** poll — never cache the token in memory.
    /// Claude Code rotates it, and a cached copy goes stale and 401s.
    static func load() throws -> ClaudeCredential {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecSuccess: break
        case errSecItemNotFound: throw CredentialError.notFound
        default: throw CredentialError.keychain(status)
        }

        guard let data = item as? Data else { throw CredentialError.malformed }

        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            let oauth = envelope.claudeAiOauth
            return ClaudeCredential(
                accessToken: oauth.accessToken,
                expiresAt: oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                organizationUUID: envelope.organizationUuid
            )
        } catch {
            throw CredentialError.malformed
        }
    }

    private struct Envelope: Decodable {
        struct OAuth: Decodable {
            let accessToken: String
            /// Milliseconds since epoch.
            let expiresAt: Double?
        }
        let claudeAiOauth: OAuth
        let organizationUuid: String?
    }
}
