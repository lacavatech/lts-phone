import Foundation

/// Answers URLSession requests from a handler, and records them.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func session() -> URLSession {
        requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            recorded.httpBody = data
        }
        Self.requests.append(recorded)
        let (status, body) = Self.handler?(recorded) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

enum Fixtures {
    static let server = URL(string: "https://pbx.example.com")!
    static let enrollToken = "spe_" + String(repeating: "a", count: 43)

    static func enrollment(device: String = "11111111-1111-4111-8111-111111111111", ext: String = "2010",
                           domain: String = "test.pbx.example.com") -> [String: Any] {
        ["device_uuid": device, "account_token": "spa_secret-\(device)",
         "account": ["domain": domain, "extension": ext, "display_name": "Front Desk"],
         "sip": ["username": ext, "password": "sip-pass-\(device)", "domain": domain, "transport": "tls"],
         "gateway": ["host": "sip-gw.example.com", "port": 5061]]
    }
}
