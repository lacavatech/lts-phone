import Foundation

/// Do not disturb and call forwarding (R10). These are the extension's own PBX settings, so they apply to
/// every phone on the extension, and each one needs the PBX permission the portal checks.
extension APIClient {
    public enum ForwardType: String, CaseIterable, Codable, Sendable, Identifiable {
        case all, busy, no_answer, not_registered
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "Forward all calls"
            case .busy: "When busy"
            case .no_answer: "When not answered"
            case .not_registered: "When no phone is connected"
            }
        }
    }

    public struct CallSettings: Decodable, Sendable, Equatable {
        public struct DoNotDisturb: Decodable, Sendable, Equatable {
            public var enabled: Bool
            public let allowed: Bool
        }

        public struct Forward: Decodable, Sendable, Equatable {
            public var enabled: Bool
            public var destination: String?
            public let allowed: Bool
        }

        public var do_not_disturb: DoNotDisturb
        public var forwarding: [String: Forward]

        public func forward(_ type: ForwardType) -> Forward {
            forwarding[type.rawValue] ?? Forward(enabled: false, destination: nil, allowed: false)
        }

        /// Where every call goes right now, if forward-all is on.
        public var forwardingAllTo: String? {
            let all = forward(.all)
            return all.enabled ? all.destination : nil
        }
    }

    public func callSettings(server: URL, token: String) async throws -> CallSettings {
        try await get(server, "call-settings", [], token: token)
    }

    public func setDoNotDisturb(server: URL, token: String, _ enabled: Bool) async throws -> CallSettings {
        try await patchCallSettings(server: server, token: token, ["do_not_disturb": enabled])
    }

    public func setForwarding(server: URL, token: String, _ type: ForwardType, enabled: Bool,
                              destination: String?) async throws -> CallSettings {
        try await patchCallSettings(server: server, token: token, ["forwarding": [type.rawValue: [
            "enabled": enabled, "destination": destination.map { $0 as Any } ?? NSNull(),
        ]]])
    }

    private func patchCallSettings(server: URL, token: String, _ body: [String: Any]) async throws -> CallSettings {
        var request = request("PATCH", Self.endpoint(server, "call-settings"), token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try await perform(request)
        switch status {
        case 200: return try decodeJSON(CallSettings.self, data)
        case 401: throw APIError.unauthorized
        case 403: throw APIError.server(status: 403, message: serverMessage(data) ?? "Your PBX account is not allowed to change this setting.")
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    /// A typed or pasted number as the PBX wants it: digits with an optional leading +.
    public static func dialableDestination(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let plus = trimmed.hasPrefix("+")
        let digits = trimmed.filter(\.isASCII).filter(\.isNumber)
        guard (2...15).contains(digits.count),
              trimmed.allSatisfy({ ($0.isASCII && $0.isNumber) || " -().+".contains($0) }),
              !trimmed.dropFirst().contains("+") else { return nil }
        return (plus ? "+" : "") + digits
    }
}
