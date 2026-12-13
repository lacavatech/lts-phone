import Foundation

/// Voicemail endpoints of the Softphone module (R8). The server scopes everything to the account's own
/// mailbox; anything else is a 404.
extension APIClient {
    public struct Voicemail: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let caller_name: String
        public let caller_number: String
        public let received_at: Date?
        public let duration: Int
        public var heard: Bool
        public let transcription: String?

        public init(id: String, caller_name: String, caller_number: String, received_at: Date?, duration: Int,
                    heard: Bool, transcription: String?) {
            self.id = id
            self.caller_name = caller_name
            self.caller_number = caller_number
            self.received_at = received_at
            self.duration = duration
            self.heard = heard
            self.transcription = transcription
        }

        /// The caller's name, else number, else "Unknown".
        public var caller: String {
            let name = caller_name.trimmingCharacters(in: .whitespaces)
            return !name.isEmpty ? name : (caller_number.isEmpty ? "Unknown" : caller_number)
        }
    }

    public struct Mailbox: Decodable, Sendable { public let mailbox: String?; public let messages: [Voicemail] }

    public func voicemails(server: URL, token: String) async throws -> Mailbox {
        try await get(server, "voicemails", [], token: token)
    }

    /// The recording (WAV or MP3).
    public func voicemailAudio(server: URL, token: String, id: String) async throws -> Data {
        let (data, status) = try await perform(request("GET", Self.endpoint(server, "voicemails/\(id)/audio"), token: token))
        switch status {
        case 200: return data
        case 401: throw APIError.unauthorized
        case 404: throw APIError.server(status: 404, message: "This voicemail is no longer available.")
        default: throw APIError.server(status: status, message: nil)
        }
    }

    @discardableResult
    public func markVoicemails(server: URL, token: String, ids: [String], heard: Bool) async throws -> Int {
        struct Updated: Decodable { let updated: Int }
        var request = request("POST", Self.endpoint(server, "voicemails/heard"), token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["ids": ids, "heard": heard])
        let (data, status) = try await perform(request)
        switch status {
        case 200: return try decodeJSON(Updated.self, data).updated
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    public func deleteVoicemail(server: URL, token: String, id: String) async throws {
        let (data, status) = try await perform(request("DELETE", Self.endpoint(server, "voicemails/\(id)"), token: token))
        switch status {
        case 204, 404: return // already gone is fine
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }
}
