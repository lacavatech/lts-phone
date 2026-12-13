import SwiftUI
import SoftphoneCore
import SoftphoneKit

/// Recent calls from the PBX across every account (R9). Tap a row to call back from the same account.
struct RecentsList: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var history: CallHistoryService
    @State private var missedOnly = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $missedOnly) {
                    Text("All").tag(false)
                    Text("Missed").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 220)
                Spacer()
                Toggle("Groups and queues", isOn: $history.includeGroups)
                    .toggleStyle(.button)
                    .font(.caption)
                    .help("Also show calls to the ring groups and queues your extensions belong to")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            list
        }
        .refreshable { await history.refresh() }
        .task {
            await history.refresh()
            history.markSeen()
        }
        .onDisappear { history.markSeen() }
    }

    private var shown: [CallHistoryEntry] {
        missedOnly ? history.entries.filter(\.call.isMissed) : history.entries
    }

    @ViewBuilder private var list: some View {
        if shown.isEmpty {
            ContentUnavailableView {
                Label(history.refreshing ? "Loading" : (missedOnly ? "No Missed Calls" : "No Recent Calls"), systemImage: "clock")
            } description: {
                Text(model.store.accounts.isEmpty ? "Add an account to see its calls." : "Calls from the last 90 days appear here.")
            }
        } else {
            List {
                if !history.unreachable.isEmpty {
                    Label("Some accounts could not be reached. Showing what was last loaded.", systemImage: "wifi.exclamationmark")
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(shown) { entry in
                    Button { callBack(entry) } label: {
                        RecentRow(entry: entry, showAccount: model.store.accounts.count > 1).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(entry.call.number.isEmpty)
                }
            }
            .listStyle(.plain)
        }
    }

    private func callBack(_ entry: CallHistoryEntry) {
        guard let account = model.store.account(id: entry.accountID), !entry.call.number.isEmpty else { return }
        model.placeCall(entry.call.number, from: account)
    }
}

struct RecentRow: View {
    let entry: CallHistoryEntry
    let showAccount: Bool

    var body: some View {
        let call = entry.call
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon).foregroundStyle(call.isMissed ? .red : .secondary).frame(width: 20)
                .accessibilityLabel(description)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.name ?? (call.number.isEmpty ? "Unknown" : PhoneFormat.display(call.number)))
                    .foregroundStyle(call.isMissed ? .red : .primary).lineLimit(1)
                HStack(spacing: 6) {
                    if call.name != nil && !call.number.isEmpty { Text(PhoneFormat.display(call.number)) }
                    if let via = call.via { Text(via.name) }
                    if showAccount { Text(entry.accountLabel) }
                    if call.result == "answered_elsewhere" { Text("Answered by someone else") }
                    if call.result == "voicemail" { Text("Voicemail") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(call.started_at, format: Calendar.current.isDateInToday(call.started_at)
                     ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                if call.duration > 0 { Text(VoicemailRow.duration(call.duration)) }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        if entry.call.direction == "out" { return "phone.arrow.up.right" }
        return entry.call.isMissed ? "phone.down" : "phone.arrow.down.left"
    }

    private var description: String {
        switch (entry.call.direction, entry.call.result) {
        case ("out", "answered"): return "Outgoing call"
        case ("out", _): return "Outgoing call, not answered"
        case (_, "answered"): return "Incoming call"
        case (_, "answered_elsewhere"): return "Incoming call, answered by someone else"
        case (_, "voicemail"): return "Missed call, went to voicemail"
        default: return "Missed call"
        }
    }
}
