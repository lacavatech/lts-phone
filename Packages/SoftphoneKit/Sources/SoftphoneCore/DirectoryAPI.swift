import Foundation

/// The account's own domain's directory and lamps (R11).
extension APIClient {
    public struct DirectoryExtension: Decodable, Sendable, Equatable, Identifiable {
        public let extension_: String
        public let name: String
        public let me: Bool
        public var id: String { extension_ }

        enum CodingKeys: String, CodingKey { case extension_ = "extension", name, me }

        public init(extension: String, name: String, me: Bool) {
            extension_ = `extension`
            self.name = name
            self.me = me
        }
    }

    public struct PhonebookContact: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let number: String
        public let phonebook: String
    }

    public struct Directory: Decodable, Sendable, Equatable {
        public let extensions: [DirectoryExtension]
        public let contacts: [PhonebookContact]
    }

    /// An extension's lamp.
    public enum Presence: String, Decodable, Sendable {
        case idle, ringing, busy, dnd, offline
    }

    public func directory(server: URL, token: String) async throws -> Directory {
        try await get(server, "directory", [], token: token)
    }

    /// Extension => lamp, or nil when the PBX could not tell (FreeSWITCH unreachable).
    public func presence(server: URL, token: String) async throws -> [String: Presence]? {
        struct States: Decodable { let states: [String: String]? }
        let states: States = try await get(server, "directory/presence", [], token: token)
        return states.states?.compactMapValues(Presence.init(rawValue:))
    }
}
