import Foundation
import linphonesw
import SoftphoneCore

/// One call as the apps see it. `id` is also the CallKit UUID on iOS.
@MainActor
public final class PhoneCall: ObservableObject, Identifiable {
    public enum State: Equatable {
        /// Incoming, reported from a push, INVITE not here yet.
        case waitingForInvite
        case ringing
        case dialing
        case remoteRinging
        case active
        case held
        case heldByRemote
        case ended
    }

    public let id: UUID
    public let isIncoming: Bool
    public let accountID: String?
    @Published public internal(set) var accountLabel: String?
    @Published public internal(set) var remoteNumber: String
    @Published public internal(set) var remoteName: String?
    @Published public internal(set) var state: State
    @Published public internal(set) var isMuted = false
    @Published public internal(set) var connectedAt: Date?
    @Published public internal(set) var isSecure = false
    public internal(set) var callID: String?

    var linphoneCall: Call?
    /// The user answered (CallKit or the Mac alert) before the INVITE arrived.
    var answerWhenInviteArrives = false
    var endedLocally = false

    init(id: UUID, isIncoming: Bool, accountID: String?, accountLabel: String?, remoteNumber: String,
         remoteName: String?, state: State, callID: String?) {
        self.id = id
        self.isIncoming = isIncoming
        self.accountID = accountID
        self.accountLabel = accountLabel
        self.remoteNumber = remoteNumber
        self.remoteName = remoteName
        self.state = state
        self.callID = callID
    }

    /// Caller name if known, else the number.
    public var remoteTitle: String { remoteName?.isEmpty == false ? remoteName! : remoteNumber }

    public var isLive: Bool { state != .ended }
}

public enum CallEndReason: Equatable, Sendable {
    case remoteEnded, localEnded, declined, unanswered, answeredElsewhere, failed(String)
}
