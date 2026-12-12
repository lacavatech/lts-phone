import Foundation

/// One enrolled extension on this device. Secrets (SIP password, account token) live in the Keychain,
/// never here. `id` is the server's device UUID, so the same extension enrolled twice is two accounts.
public struct SoftphoneAccount: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let server: URL
    public let domain: String
    public let `extension`: String
    public var displayName: String
    public var label: String
    public let sipUsername: String
    public let transport: String
    public let gatewayHost: String
    public let gatewayPort: Int
    public let enrolledAt: Date

    public init(id: String, server: URL, domain: String, extension: String, displayName: String, label: String? = nil,
                sipUsername: String, transport: String, gatewayHost: String, gatewayPort: Int, enrolledAt: Date = Date()) {
        self.id = id
        self.server = server
        self.domain = domain
        self.extension = `extension`
        self.displayName = displayName
        self.label = label ?? Self.defaultLabel(extension: `extension`, domain: domain)
        self.sipUsername = sipUsername
        self.transport = transport
        self.gatewayHost = gatewayHost
        self.gatewayPort = gatewayPort
        self.enrolledAt = enrolledAt
    }

    /// "2010 · test" for 2010@test.pbx.lacavatech.com: short enough for the call screen.
    public static func defaultLabel(extension: String, domain: String) -> String {
        let first = domain.split(separator: ".").first.map(String.init) ?? domain
        return "\(`extension`) · \(first)"
    }

    /// The address-of-record, which is how calls are matched to accounts.
    public var aor: String { "\(sipUsername)@\(domain)".lowercased() }
}

public struct AccountSecrets: Sendable, Equatable {
    public let sipPassword: String
    public let accountToken: String
    public init(sipPassword: String, accountToken: String) {
        self.sipPassword = sipPassword
        self.accountToken = accountToken
    }
}
