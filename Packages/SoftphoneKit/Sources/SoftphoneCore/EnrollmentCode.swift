import Foundation

/// What an admin hands to a user: the QR content (`{"v":1,"url":…,"token":…}`), or the same as a link
/// (`ltsphone://enroll?url=…&token=…`) for the Mac. Only HTTPS servers and `spe_` codes are accepted.
public struct EnrollmentCode: Equatable, Sendable {
    public static let urlScheme = "ltsphone"
    public let server: URL
    public let token: String

    public init(server: URL, token: String) {
        self.server = server
        self.token = token
    }

    public enum ParseError: Error, Equatable, LocalizedError {
        case unrecognized, insecureServer, badToken
        public var errorDescription: String? {
            switch self {
            case .unrecognized: "This is not a softphone enrollment code."
            case .insecureServer: "The enrollment code points to a server without HTTPS."
            case .badToken: "The enrollment code is incomplete."
            }
        }
    }

    public static func parse(_ text: String) throws -> EnrollmentCode {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var server: String?
        var token: String?

        if text.hasPrefix("{") {
            struct Payload: Decodable { let v: Int?; let url: String?; let token: String? }
            guard let data = text.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  payload.v == nil || payload.v == 1
            else { throw ParseError.unrecognized }
            server = payload.url
            token = payload.token
        } else if let components = URLComponents(string: text), components.scheme?.lowercased() == urlScheme,
                  components.host == "enroll" {
            server = components.queryItems?.first { $0.name == "url" }?.value
            token = components.queryItems?.first { $0.name == "token" }?.value
        } else {
            throw ParseError.unrecognized
        }

        guard let server, let url = URL(string: server), let host = url.host, !host.isEmpty else {
            throw ParseError.unrecognized
        }
        guard url.scheme?.lowercased() == "https" else { throw ParseError.insecureServer }
        guard let token, token.hasPrefix("spe_"), token.count >= 20, token.count <= 100,
              token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              token.allSatisfy(\.isASCII)
        else { throw ParseError.badToken }
        return EnrollmentCode(server: url, token: token)
    }

    /// The link form, for sharing with a Mac.
    public var link: URL {
        var components = URLComponents()
        components.scheme = Self.urlScheme
        components.host = "enroll"
        components.queryItems = [URLQueryItem(name: "url", value: server.absoluteString),
                                 URLQueryItem(name: "token", value: token)]
        return components.url!
    }
}
