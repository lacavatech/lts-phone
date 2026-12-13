import SwiftUI
import SoftphoneCore
import SoftphoneKit

// Screens shared by the iPhone and Mac apps.

struct KeypadView: View {
    let onKey: (Character) -> Void
    private let rows: [[(Character, String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]

    var body: some View {
        Grid(horizontalSpacing: 18, verticalSpacing: 12) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row], id: \.0) { key, letters in
                        Button { onKey(key) } label: {
                            VStack(spacing: 0) {
                                Text(String(key)).font(.title).monospacedDigit()
                                Text(letters).font(.caption2).foregroundStyle(.secondary).frame(height: 12)
                            }
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(.quaternary))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(key))
                        .modifier(LongPressZeroForPlus(key: key, onKey: onKey))
                    }
                }
            }
        }
    }
}

/// Holding 0 types +, as on the iPhone keypad.
private struct LongPressZeroForPlus: ViewModifier {
    let key: Character
    let onKey: (Character) -> Void
    func body(content: Content) -> some View {
        if key == "0" {
            content.simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in onKey("+") })
        } else {
            content
        }
    }
}

struct AccountPicker: View {
    @ObservedObject var model: PhoneModel
    @Binding var selection: String?

    var body: some View {
        Picker("Call from", selection: $selection) {
            ForEach(model.store.accounts) { account in
                Text(account.label).tag(Optional(account.id))
            }
        }
        .pickerStyle(.menu)
    }
}

struct DialerView: View {
    @ObservedObject var model: PhoneModel
    @State private var number = ""
    @State private var accountID: String?

    var body: some View {
        VStack(spacing: 16) {
            if model.store.accounts.isEmpty {
                ContentUnavailableView("No accounts", systemImage: "person.crop.circle.badge.plus",
                                       description: Text("Add an account with the code from your administrator."))
            } else {
                AccountPicker(model: model, selection: $accountID)
                if let accountID, model.callSettings.doNotDisturb(accountID: accountID) {
                    Label("Do Not Disturb is on", systemImage: "moon.fill").font(.caption).foregroundStyle(.purple)
                }
                TextField("Number", text: $number)
                    .font(.largeTitle.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .keyboardType(.phonePad)
                    #endif
                    .onSubmit(call)
                KeypadView { key in
                    number.append(key)
                    if key != "+" { model.playKeyTone(key) }
                }
                HStack(spacing: 40) {
                    Color.clear.frame(width: 44, height: 44)
                    Button(action: call) {
                        Image(systemName: "phone.fill").font(.title).foregroundStyle(.white)
                            .frame(width: 64, height: 64).background(Circle().fill(.green))
                    }
                    .buttonStyle(.plain)
                    .disabled(SIPEngine.dialableNumber(number) == nil || selectedAccount == nil)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("Call")
                    Button { if !number.isEmpty { number.removeLast() } } label: {
                        Image(systemName: "delete.left").font(.title2).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .opacity(number.isEmpty ? 0 : 1)
                    .accessibilityLabel("Delete")
                }
            }
        }
        .padding()
        .onAppear { if accountID == nil { accountID = model.store.defaultOutgoingAccount?.id } }
        .onChange(of: model.store.accounts) { _, accounts in
            if accountID.flatMap(model.store.account(id:)) == nil { accountID = model.store.defaultOutgoingAccount?.id ?? accounts.first?.id }
        }
    }

    private var selectedAccount: SoftphoneAccount? { accountID.flatMap(model.store.account(id:)) }

    private func call() {
        guard let account = selectedAccount, SIPEngine.dialableNumber(number) != nil else { return }
        model.placeCall(number, from: account)
        number = ""
    }
}

struct RegistrationBadge: View {
    let status: RegistrationStatus
    var body: some View {
        switch status {
        case .registered: Label("Ready", systemImage: "circle.fill").foregroundStyle(.green)
        case .progress: Label("Connecting", systemImage: "circle.dotted").foregroundStyle(.orange)
        case .off: Label("Off", systemImage: "circle").foregroundStyle(.secondary)
        case .failed(let message): Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
        }
    }
}

struct AccountsView: View {
    @ObservedObject var model: PhoneModel
    let addAccount: () -> Void
    let openSettings: (SoftphoneAccount) -> Void
    @State private var renaming: SoftphoneAccount?
    @State private var newLabel = ""
    @State private var confirmingSignOut: SoftphoneAccount?

    var body: some View {
        List {
            ForEach(model.store.accounts) { account in
                Button { openSettings(account) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(account.label).font(.headline)
                            Text("\(account.displayName) · \(account.extension)@\(account.domain)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            RegistrationBadge(status: model.status(of: account)).font(.caption).labelStyle(.titleAndIcon)
                            CallSettingsSummary(settings: model.callSettings.settings[account.id])
                                .font(.caption).labelStyle(.titleAndIcon)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Do Not Disturb and call forwarding")
                .contextMenu {
                    Button("Call Settings…") { openSettings(account) }
                    Button("Rename…") { newLabel = account.label; renaming = account }
                    Button("Sign Out…", role: .destructive) { confirmingSignOut = account }
                }
                .swipeActions {
                    Button("Sign Out", role: .destructive) { confirmingSignOut = account }
                    Button("Rename") { newLabel = account.label; renaming = account }
                }
            }
            Button(action: addAccount) { Label("Add Account", systemImage: "plus") }
        }
        .alert("Rename account", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Label", text: $newLabel)
            Button("Save") { if let renaming { model.rename(renaming, to: newLabel) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Sign out of \(confirmingSignOut?.label ?? "")?",
                            isPresented: Binding(get: { confirmingSignOut != nil }, set: { if !$0 { confirmingSignOut = nil } }),
                            titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                if let account = confirmingSignOut { Task { await model.signOut(account) } }
            }
        } message: {
            Text("This device stops ringing for this extension. You will need a new code to add it again.")
        }
    }
}

/// Paste a code or link. The iPhone adds a QR scanner on top of this.
struct AddAccountForm: View {
    @ObservedObject var model: PhoneModel
    let onDone: () -> Void
    @State var code = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste the enrollment code or link from your administrator. Codes expire after 15 minutes and work once.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Code or link", text: $code, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onDone)
                Button(working ? "Adding…" : "Add Account") { Task { await submit(code) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    func submit(_ text: String) async {
        working = true
        error = nil
        defer { working = false }
        do {
            _ = try await model.enroll(text)
            onDone()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CallDuration: View {
    let since: Date?
    var body: some View {
        if let since {
            TimelineView(.periodic(from: since, by: 1)) { context in
                let seconds = max(0, Int(context.date.timeIntervalSince(since)))
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
            }
        }
    }
}

struct CallView: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var call: PhoneCall
    @State private var showingKeypad = false
    @State private var showingTransfer = false
    @State private var transferNumber = ""

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text(call.remoteTitle).font(.title).lineLimit(1)
                if call.remoteName != nil, call.remoteName != call.remoteNumber {
                    Text(call.remoteNumber).foregroundStyle(.secondary)
                }
                if let label = call.accountLabel {
                    Label(label, systemImage: "person.crop.circle").font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(stateText)
                    CallDuration(since: call.state == .active || call.state == .held ? call.connectedAt : nil)
                    if call.isSecure { Image(systemName: "lock.fill").accessibilityLabel("Encrypted") }
                }
                .font(.callout).foregroundStyle(.secondary)
            }

            if call.isIncoming && (call.state == .ringing || call.state == .waitingForInvite) {
                HStack(spacing: 60) {
                    roundButton("phone.down.fill", "Decline", tint: .red) { model.end(call) }
                    roundButton("phone.fill", "Answer", tint: .green) { model.answer(call) }
                }
            } else {
                if showingKeypad {
                    KeypadView { model.sendDTMF($0, on: call) }
                } else {
                    Grid(horizontalSpacing: 28, verticalSpacing: 18) {
                        GridRow {
                            toggle("mic.slash.fill", "Mute", on: model.engine.isMicrophoneMuted) { model.setMuted(!model.engine.isMicrophoneMuted) }
                            toggle("circle.grid.3x3.fill", "Keypad", on: false) { showingKeypad = true }
                            toggle("speaker.wave.3.fill", "Speaker", on: model.engine.isSpeakerOn) { model.setSpeaker(!model.engine.isSpeakerOn) }
                        }
                        GridRow {
                            toggle("pause.fill", "Hold", on: call.state == .held) { model.setHeld(call, call.state != .held) }
                            toggle("arrow.turn.up.right", "Transfer", on: false) { showingTransfer = true }
                            if let held = heldCall, held.id != call.id {
                                toggle("arrow.triangle.merge", "Complete", on: false) { model.completeTransfer(held, to: call) }
                            } else {
                                Color.clear.frame(width: 64, height: 64)
                            }
                        }
                    }
                }
                HStack(spacing: 40) {
                    if showingKeypad { Button("Hide Keypad") { showingKeypad = false } }
                    roundButton("phone.down.fill", "End", tint: .red) { model.end(call) }
                }
            }
        }
        .padding()
        .sheet(isPresented: $showingTransfer) { transferSheet }
    }

    /// Another call on hold: the caller waiting during an attended transfer.
    private var heldCall: PhoneCall? { model.calls.first { $0.id != call.id && $0.state == .held } }

    private var stateText: String {
        switch call.state {
        case .waitingForInvite: "Connecting…"
        case .ringing: "Incoming call"
        case .dialing: "Calling…"
        case .remoteRinging: "Ringing…"
        case .active: ""
        case .held: "On hold"
        case .heldByRemote: "Held by other party"
        case .ended: "Call ended"
        }
    }

    private var transferSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Transfer \(call.remoteTitle)").font(.headline)
            TextField("Extension or number", text: $transferNumber)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.phonePad)
                #endif
            Text("Transfer now sends the caller straight there. Talk first puts the caller on hold and calls the other person; then tap Complete.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", role: .cancel) { showingTransfer = false }
                Spacer()
                Button("Talk First") {
                    model.startConsultation(for: call, to: transferNumber)
                    showingTransfer = false
                }
                Button("Transfer Now") {
                    model.blindTransfer(call, to: transferNumber)
                    showingTransfer = false
                }
                .buttonStyle(.borderedProminent)
            }
            .disabled(SIPEngine.dialableNumber(transferNumber) == nil)
        }
        .padding()
        .presentationDetents([.medium])
        .frame(minWidth: 320)
    }

    private func roundButton(_ symbol: String, _ label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title).foregroundStyle(.white)
                .frame(width: 64, height: 64).background(Circle().fill(tint))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toggle(_ symbol: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title2)
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)))
                Text(label).font(.caption)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
