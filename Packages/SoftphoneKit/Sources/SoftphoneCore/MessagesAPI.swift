import Foundation

/// Messaging endpoints of the Softphone module. Every call is scoped by the account token; the server
/// decides which numbers and conversations the account may see.
extension APIClient {
    public struct LastMessage: Decodable, Sendable, Equatable {
        public let id: String
        public let direction: String
        public let text: String
        public let has_media: Bool
        public let created_at: Date
    }

    public struct Conversation: Decodable, Sendable, Equatable {
        public let local: String
        public let remote: String
        public let message_group_uuid: String?
        public let recipients: [String]
        public let unread: Int
        public let last_message: LastMessage
    }

    public struct ConversationPage: Decodable, Sendable { public let conversations: [Conversation]; public let has_more: Bool }

    public struct Media: Decodable, Sendable, Equatable, Hashable {
        public let index: Int
        public let name: String?
        public let mime_type: String?
        public let path: String
        public var isImage: Bool { mime_type?.hasPrefix("image/") ?? false }
    }

    public struct Message: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let direction: String
        public let text: String
        public let status: String?
        public let source: String?
        public let created_at: Date?
        public let media: [Media]
        public var isOutgoing: Bool { direction == "out" }
    }

    /// Newest first. `before` is the oldest message ID already shown.
    public struct MessagePage: Decodable, Sendable { public let messages: [Message]; public let has_more: Bool }

    public struct SentMessage: Decodable, Sendable, Equatable {
        public let id: String
        public let local: String
        public let remote: String
        public let text: String
        public let status: String?
        public let created_at: Date?
    }

    public struct Attachment: Sendable {
        public let data: Data
        public let filename: String
        public let mimeType: String
        public init(data: Data, filename: String, mimeType: String) {
            self.data = data
            self.filename = filename
            self.mimeType = mimeType
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = ISO8601DateFormatter().date(from: text) ?? withFraction.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return decoder
    }()

    public func conversations(server: URL, token: String, before: Date? = nil, limit: Int = 50) async throws -> ConversationPage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: ISO8601DateFormatter().string(from: before))) }
        return try await get(server, "conversations", query, token: token)
    }

    public func messages(server: URL, token: String, local: String, remote: String, before: String? = nil, limit: Int = 50) async throws -> MessagePage {
        var query = [URLQueryItem(name: "local", value: local), URLQueryItem(name: "remote", value: remote),
                     URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        return try await get(server, "conversations/messages", query, token: token)
    }

    /// Sends text and/or attachments. Reusing `idempotencyKey` after a timeout returns the first send.
    public func send(server: URL, token: String, local: String, remote: String, text: String?,
                     attachments: [Attachment] = [], idempotencyKey: String) async throws -> SentMessage {
        struct Wrapper: Decodable { let message: SentMessage }
        let boundary = "softphone-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("local", local)
        field("remote", remote)
        if let text, !text.isEmpty { field("text", text) }
        for attachment in attachments {
            let safeName = attachment.filename.filter { $0.isLetter || $0.isNumber || ".-_".contains($0) }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"media[]\"; filename=\"\(safeName.isEmpty ? "image" : safeName)\"\r\nContent-Type: \(attachment.mimeType)\r\n\r\n".utf8))
            body.append(attachment.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = request("POST", Self.endpoint(server, "messages"), token: token)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = body
        request.timeoutInterval = 60
        let (data, status) = try await perform(request)
        switch status {
        case 200, 201: return try decodeJSON(Wrapper.self, data).message
        case 401: throw APIError.unauthorized
        case 403: throw APIError.server(status: 403, message: "This account cannot text from that number.")
        case 413: throw APIError.server(status: 413, message: "The picture is too large to send.")
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    @discardableResult
    public func markRead(server: URL, token: String, local: String, remote: String, messageIDs: [String]) async throws -> Int {
        struct Marked: Decodable { let marked: Int }
        var request = request("POST", Self.endpoint(server, "conversations/read"), token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["local": local, "remote": remote, "message_uuids": messageIDs])
        let (data, status) = try await perform(request)
        switch status {
        case 200: return try decodeJSON(Marked.self, data).marked
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    /// Downloads an attachment. `path` is the server-relative path from a message's media item.
    public func media(server: URL, token: String, path: String) async throws -> Data {
        guard path.hasPrefix("/api/softphone/v1/media/"), let url = URL(string: path, relativeTo: server) else {
            throw APIError.badResponse
        }
        let (data, status) = try await perform(request("GET", url.absoluteURL, token: token))
        switch status {
        case 200: return data
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: nil)
        }
    }

    /// The APNs token for message notifications on this device.
    public func setPushToken(server: URL, token: String, pushToken: String, sandbox: Bool) async throws {
        var request = request("PUT", Self.endpoint(server, "push-token"), token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["push_token": pushToken,
                                                                       "push_environment": sandbox ? "sandbox" : "production"])
        let (data, status) = try await perform(request)
        switch status {
        case 200, 204: return
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ server: URL, _ path: String, _ query: [URLQueryItem], token: String) async throws -> T {
        var components = URLComponents(url: Self.endpoint(server, path), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        let (data, status) = try await perform(request("GET", components.url!, token: token))
        switch status {
        case 200: return try decodeJSON(T.self, data)
        case 401: throw APIError.unauthorized
        case 403, 404: throw APIError.server(status: status, message: "This conversation is not available to this account.")
        default: throw APIError.server(status: status, message: serverMessage(data))
        }
    }

    private func request(_ method: String, _ url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
            return (data, http.statusCode)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.network(error.localizedDescription)
        }
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try Self.decoder.decode(type, from: data) } catch { throw APIError.badResponse }
    }

    private func serverMessage(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
    }
}
