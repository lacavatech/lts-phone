import Foundation

/// Call history endpoint of the Softphone module (R9). The server returns only this extension's calls,
/// plus, when asked, calls to its own ring groups and queues.
extension APIClient {
    public struct CallRecord: Decodable, Sendable, Equatable, Identifiable {
        public struct Via: Decodable, Sendable, Equatable { public let type: String; public let name: String }
        public let id: String
        /// "in" or "out", from this extension's side.
        public let direction: String
        /// answered, answered_elsewhere, missed, voicemail, cancelled, failed
        public let result: String
        public let name: String?
        public let number: String
        public let started_at: Date
        public let duration: Int
        public let via: Via?

        public init(id: String, direction: String, result: String, name: String?, number: String, started_at: Date,
                    duration: Int, via: Via?) {
            self.id = id
            self.direction = direction
            self.result = result
            self.name = name
            self.number = number
            self.started_at = started_at
            self.duration = duration
            self.via = via
        }

        public var isMissed: Bool { direction == "in" && (result == "missed" || result == "voicemail") }
    }

    public struct CallPage: Decodable, Sendable { public let calls: [CallRecord]; public let has_more: Bool }

    public func calls(server: URL, token: String, groups: Bool, before: Date? = nil, limit: Int = 100) async throws -> CallPage {
        var query = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "groups", value: groups ? "1" : "0")]
        if let before { query.append(URLQueryItem(name: "before", value: ISO8601DateFormatter().string(from: before))) }
        return try await get(server, "calls", query, token: token)
    }
}
