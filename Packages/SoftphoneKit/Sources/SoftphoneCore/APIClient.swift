import Foundation

public enum Platform: String, Sendable { case ios, macos }

/// Client for the FS PBX Softphone module (`/api/softphone/v1`). Never logs tokens or passwords.
public struct APIClient: Sendable {
    public enum APIError: Error, Equatable, LocalizedError {
        /// The account token is no longer valid: the device was revoked or the extension changed.
        case unauthorized
        case invalidCode(String)
        case conflict(String)
        case server(status: Int, message: String?)
        case network(String)
        case badResponse

        public var errorDescription: String? {
            switch self {
            case .unauthorized: "This account was signed out by the server."
            case .invalidCode(let message), .conflict(let message): message
            case .server(let status, let message): message ?? "The server returned an error (\(status))."
            case .network(let message): message
            case .badResponse: "The server sent an unexpected response."
            }
        }
    }

    public struct Enrollment: Decodable, Sendable, Equatable {
        public struct Account: Decodable, Sendable, Equatable { public let domain: String; public let `extension`: String; public let display_name: String? }
        public struct SIP: Decodable, Sendable, Equatable { public let username: String; public let password: String; public let domain: String; public let transport: String }
        public struct Gateway: Decodable, Sendable, Equatable { public let host: String; public let port: Int }
        public let device_uuid: String
        public let account_token: String
        public let account: Account
        public let sip: SIP
        public let gateway: Gateway
    }

    public struct AccountInfo: Decodable, Sendable, Equatable {
        public let domain: String
        public let `extension`: String
        public let display_name: String
        public let numbers: [String]
    }

    let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func endpoint(_ server: URL, _ path: String) -> URL {
        server.appendingPathComponent("api/softphone/v1").appendingPathComponent(path)
    }

    public func enroll(_ code: EnrollmentCode, platform: Platform, deviceName: String?) async throws -> Enrollment {
        var body: [String: String] = ["token": code.token, "platform": platform.rawValue]
        if let deviceName, !deviceName.isEmpty { body["name"] = String(deviceName.prefix(100)) }
        let (data, status) = try await send("POST", Self.endpoint(code.server, "enroll"), token: nil, json: body)
        switch status {
        case 201: return try decode(Enrollment.self, data)
        case 422: throw APIError.invalidCode(message(data) ?? "This enrollment code is invalid or has expired.")
        case 409: throw APIError.conflict(message(data) ?? "This extension cannot be enrolled yet.")
        case 429: throw APIError.server(status: 429, message: "Too many attempts. Wait a minute and try again.")
        default: throw APIError.server(status: status, message: message(data))
        }
    }

    public func account(server: URL, token: String) async throws -> AccountInfo {
        struct Wrapper: Decodable { let account: AccountInfo }
        let (data, status) = try await send("GET", Self.endpoint(server, "account"), token: token, json: nil)
        switch status {
        case 200: return try decode(Wrapper.self, data).account
        case 401: throw APIError.unauthorized
        default: throw APIError.server(status: status, message: message(data))
        }
    }

    /// Sign this account out on the server: ends its token and, for the last device, restores the extension.
    public func signOut(server: URL, token: String) async throws {
        let (data, status) = try await send("DELETE", Self.endpoint(server, "device"), token: token, json: nil)
        switch status {
        case 204, 401: return // 401: already signed out
        default: throw APIError.server(status: status, message: message(data))
        }
    }

    private func send(_ method: String, _ url: URL, token: String?, json: [String: String]?) async throws -> (Data, Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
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

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw APIError.badResponse }
    }

    private func message(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
    }
}
