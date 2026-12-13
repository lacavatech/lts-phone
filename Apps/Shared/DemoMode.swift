#if DEBUG
import Foundation
import SoftphoneCore

/// App Store screenshots: launched with `-demo`, the app shows one made-up account whose server answers
/// from canned data inside the app (DemoAPI), and never starts the phone engine. Debug builds only, so it
/// can't ship. Every name and number here is fictional (555-01xx numbers are reserved for fiction).
/// `-demoScreen keypad|recents|messages|thread|voicemail|contacts|accounts` picks the screen.
enum Demo {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-demo")
    static var screen: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demoScreen"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static let host = "demo.ltsphone.invalid"
    static let texting = "+14045550100"
    static let threadRemote = "+14045550142"
    static var threadKey: ConversationKey { ConversationKey(accountID: account.id, local: texting, remote: threadRemote) }

    static let account = SoftphoneAccount(
        id: "demo-account", server: URL(string: "https://\(host)")!, domain: "northside.example", extension: "201",
        displayName: "Jordan Lee", label: "Northside Dental", sipUsername: "201", transport: "tls",
        gatewayHost: host, gatewayPort: 5061)

    @MainActor static func install(store: AccountStore, secrets: SecretStore) {
        URLProtocol.registerClass(DemoAPI.self)
        try? secrets.save(AccountSecrets(sipPassword: "demo", accountToken: "demo"), for: account.id)
        if store.account(id: account.id) == nil { store.add(account) }
        store.lastUsedAccountID = account.id
    }

    static let defaults = UserDefaults(suiteName: "com.lacavatech.softphone.demo")!

    /// Stand-ins for the device's own contacts.
    static let deviceContacts: [(name: String, number: String)] = [
        ("Maya Patel", "+1 404-555-0142"), ("Chris Romero", "+1 678-555-0110"), ("Sam Okafor", "+1 404-555-0133"),
    ]
}

/// Answers the Softphone module API for the demo account.
final class DemoAPI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == Demo.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path.replacingOccurrences(of: "/api/softphone/v1/", with: "") ?? ""
        let body: Any
        var status = 200
        switch (request.httpMethod ?? "GET", path) {
        case (_, "account"):
            body = ["account": ["domain": "northside.example", "extension": "201", "display_name": "Jordan Lee",
                                "numbers": [Demo.texting]]]
        case (_, "conversations"): body = ["conversations": Self.conversations, "has_more": false]
        case (_, "conversations/messages"): body = ["messages": Self.thread, "has_more": false]
        case (_, "conversations/read"): body = ["marked": 0]
        case (_, "voicemails"): body = ["mailbox": "201", "messages": Self.voicemails]
        case (_, "calls"): body = ["calls": Self.calls, "has_more": false]
        case (_, "directory"): body = Self.directory
        case (_, "directory/presence"): body = ["states": Self.presence]
        case (_, "call-settings"): body = Self.callSettings
        default:
            status = 404
            body = ["message": "Not in the demo."]
        }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func ago(_ minutes: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-minutes * 60))
    }

    private static var conversations: [[String: Any]] {
        func convo(_ remote: String, _ text: String, _ minutes: Double, unread: Int, out: Bool = false, media: Bool = false) -> [String: Any] {
            ["local": Demo.texting, "remote": remote, "message_group_uuid": NSNull(), "recipients": [remote], "unread": unread,
             "last_message": ["id": "demo-last-\(remote)", "direction": out ? "out" : "in", "text": text, "has_media": media,
                              "created_at": ago(minutes)]]
        }
        return [
            convo(Demo.threadRemote, "Perfect, thank you! See you at 2:30.", 4, unread: 1),
            convo("+14045550177", "Is Thursday at 10 still open for a cleaning?", 38, unread: 2),
            convo("+16785550110", "Thanks for fitting me in today!", 190, unread: 0),
            convo("+17705550190", "Lab results attached.", 60 * 5, unread: 0, media: true),
            convo("+14045550133", "Sounds good, I'll bring the forms.", 60 * 26, unread: 0, out: true),
        ]
    }

    private static var thread: [[String: Any]] {
        func message(_ text: String, out: Bool, _ minutes: Double) -> [String: Any] {
            ["id": "demo-msg-\(Int(minutes))", "direction": out ? "out" : "in", "text": text, "status": out ? "delivered" : NSNull(),
             "source": out ? Demo.texting : Demo.threadRemote, "created_at": ago(minutes), "media": []]
        }
        // Newest first.
        return [
            message("Perfect, thank you! See you at 2:30.", out: false, 4),
            message("You're all set for today at 2:30 with Dr. Shah. Reply here if anything changes.", out: true, 6),
            message("2:30 works great.", out: false, 9),
            message("Hi Maya, we can see you today at 11:15 or 2:30. Which works better?", out: true, 12),
            message("Hi! My crown came loose this morning. Any chance I can get in today?", out: false, 15),
        ]
    }

    private static var voicemails: [[String: Any]] {
        func vm(_ name: String, _ number: String, _ minutes: Double, _ seconds: Int, heard: Bool, _ text: String) -> [String: Any] {
            ["id": "demo-vm-\(Int(minutes))", "caller_name": name, "caller_number": number, "received_at": ago(minutes),
             "duration": seconds, "heard": heard, "transcription": text]
        }
        return [
            vm("Chris Romero", "+16785550110", 22, 31, heard: false,
               "Hi, it's Chris. I need to move my Friday appointment to next week if you have anything. Thanks!"),
            vm("Lakeside Lab", "+17705550190", 95, 48, heard: false,
               "This is Lakeside Lab calling about the case for patient Okafor. It's ready for pickup after 3."),
            vm("", "+14045550188", 60 * 20, 17, heard: true, "Hi, I'm calling to ask whether you take Delta Dental. Please call me back."),
            vm("Sam Okafor", "+14045550133", 60 * 50, 24, heard: true, "Hey, just confirming I got the forms. See you next week."),
        ]
    }

    private static var calls: [[String: Any]] {
        func call(_ dir: String, _ result: String, _ name: String?, _ number: String, _ minutes: Double, _ seconds: Int,
                  via: [String: String]? = nil) -> [String: Any] {
            ["id": "demo-call-\(Int(minutes))", "direction": dir, "result": result, "name": name ?? NSNull(), "number": number,
             "started_at": ago(minutes), "duration": seconds, "via": via ?? NSNull()]
        }
        return [
            call("in", "answered", "Maya Patel", "+14045550142", 18, 184),
            call("in", "voicemail", "Chris Romero", "+16785550110", 23, 0),
            call("out", "answered", "Lakeside Lab", "+17705550190", 70, 312),
            call("in", "missed", nil, "+14045550188", 60 * 3, 0, via: ["type": "ring_group", "name": "Front Desk"]),
            call("in", "answered", "Alex Kim", "204", 60 * 4, 95),
            call("out", "answered", "Peachtree Pharmacy", "+14045550156", 60 * 6, 140),
            call("in", "answered_elsewhere", "Sam Okafor", "+14045550133", 60 * 26, 0, via: ["type": "ring_group", "name": "Front Desk"]),
            call("out", "answered", "Priya Shah", "205", 60 * 27, 62),
        ]
    }

    private static var directory: [String: Any] {
        let people: [(String, String)] = [
            ("201", "Jordan Lee"), ("202", "Front Desk"), ("203", "Billing"), ("204", "Alex Kim"), ("205", "Dr. Priya Shah"),
            ("206", "Marcus Bell"), ("207", "Hygiene Room 1"), ("208", "Elena Garcia"), ("209", "Sterilization"),
        ]
        return [
            "extensions": people.map { ["extension": $0.0, "name": $0.1, "me": $0.0 == "201"] },
            "contacts": [
                ["id": "pb1", "name": "Lakeside Lab", "number": "+17705550190", "phonebook": "Vendors"],
                ["id": "pb2", "name": "Peachtree Pharmacy", "number": "+14045550156", "phonebook": "Vendors"],
                ["id": "pb3", "name": "Delta Dental Claims", "number": "+18005550123", "phonebook": "Vendors"],
            ],
        ]
    }

    private static let presence: [String: String] = [
        "201": "idle", "202": "busy", "203": "idle", "204": "ringing", "205": "busy", "206": "dnd", "207": "idle",
        "208": "offline", "209": "idle",
    ]

    private static var callSettings: [String: Any] {
        let off: [String: Any] = ["enabled": false, "destination": NSNull(), "allowed": true]
        return ["do_not_disturb": ["enabled": false, "allowed": true],
                "forwarding": ["all": off, "busy": off, "no_answer": ["enabled": true, "destination": "+14045550199", "allowed": true],
                               "not_registered": off]]
    }
}
#endif
