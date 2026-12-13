import SwiftUI
import PhotosUI
import SoftphoneCore
#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

extension Notification.Name {
    /// Posted with a ConversationKey when a message notification arrives, so an open thread refreshes.
    static let softphoneMessageArrived = Notification.Name("LTSPhoneMessageArrived")
}

enum PhoneFormat {
    /// +17705550109 → (770) 555-0109; anything else unchanged.
    static func display(_ number: String) -> String {
        let digits = number.filter(\.isNumber)
        let national = digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
        guard national.count == 10, number.hasPrefix("+1") || digits.count == 10 else { return number }
        let a = national.prefix(3), b = national.dropFirst(3).prefix(3), c = national.suffix(4)
        return "(\(a)) \(b)-\(c)"
    }

    /// The people in a conversation: their contact names where known, else their numbers.
    static func title(_ conversation: APIClient.Conversation, name: (String) -> String? = { _ in nil }) -> String {
        conversation.recipients.map { name($0) ?? display($0) }.joined(separator: ", ")
    }

    /// US numbers as E.164, and + numbers kept; nil when it isn't a phone number. The server checks again.
    static func e164(_ input: String) -> String? {
        let digits = input.filter { $0.isASCII && $0.isNumber }
        if digits.count == 10 { return "+1" + digits }
        if digits.count == 11, digits.hasPrefix("1") { return "+" + digits }
        if input.trimmingCharacters(in: .whitespaces).hasPrefix("+"), (8...15).contains(digits.count) { return "+" + digits }
        return nil
    }
}

// MARK: Thread model

struct PendingMessage: Identifiable, Equatable {
    let id: String // also the idempotency key, so a retry cannot send twice
    let text: String
    let picture: Data?
    var failed: String?
}

@MainActor
final class ThreadModel: ObservableObject {
    @Published private(set) var key: ConversationKey
    @Published private(set) var messages: [APIClient.Message] = [] // oldest first
    @Published private(set) var pending: [PendingMessage] = []
    @Published private(set) var hasMore = false
    @Published private(set) var loading = false
    @Published var error: String?

    let messaging: MessagingService
    private var markedRead: Set<String> = []

    init(key: ConversationKey, messaging: MessagingService) {
        self.key = key
        self.messaging = messaging
    }

    /// Loads or refreshes the newest page and merges it with what is shown.
    func refresh() async {
        guard !key.remote.isEmpty else { return }
        loading = messages.isEmpty
        defer { loading = false }
        do {
            let page = try await messaging.messages(key)
            merge(page.messages)
            if messages.count == page.messages.count { hasMore = page.has_more }
            error = nil
            await markIncomingRead()
        } catch {
            if messages.isEmpty { self.error = error.localizedDescription }
        }
    }

    func loadOlder() async {
        guard hasMore, let oldest = messages.first else { return }
        do {
            let page = try await messaging.messages(key, before: oldest.id)
            merge(page.messages)
            hasMore = page.has_more
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func merge(_ incoming: [APIClient.Message]) {
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for message in incoming { byID[message.id] = message }
        messages = byID.values.sorted { ($0.created_at ?? .distantPast, $0.id) < ($1.created_at ?? .distantPast, $1.id) }
    }

    private func markIncomingRead() async {
        let ids = messages.filter { !$0.isOutgoing && !markedRead.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        markedRead.formUnion(ids)
        await messaging.markRead(key, messageIDs: Array(ids.suffix(500)))
    }

    func send(text: String, picture: Data?) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || picture != nil else { return }
        let message = PendingMessage(id: "send-\(UUID().uuidString)", text: trimmed, picture: picture)
        pending.append(message)
        await deliver(message)
    }

    func retry(_ message: PendingMessage) async {
        guard let index = pending.firstIndex(where: { $0.id == message.id }) else { return }
        pending[index].failed = nil
        await deliver(pending[index])
    }

    func discard(_ message: PendingMessage) { pending.removeAll { $0.id == message.id } }

    private func deliver(_ message: PendingMessage) async {
        let attachments = message.picture.map { [APIClient.Attachment(data: $0, filename: "picture.jpg", mimeType: "image/jpeg")] } ?? []
        do {
            let sent = try await messaging.send(key, text: message.text.isEmpty ? nil : message.text,
                                                attachments: attachments, idempotencyKey: message.id)
            if sent.remote != key.remote {
                // A new conversation: the server normalized the number we typed.
                key = ConversationKey(accountID: key.accountID, local: key.local, remote: sent.remote)
            }
            pending.removeAll { $0.id == message.id }
            await refresh()
            await messaging.refreshInbox()
        } catch {
            if let index = pending.firstIndex(where: { $0.id == message.id }) {
                pending[index].failed = error.localizedDescription
            }
        }
    }
}

// MARK: Pictures

@MainActor
final class MediaCache {
    static let shared = MediaCache()
    private let cache = NSCache<NSString, NSData>()

    func data(accountID: String, path: String, messaging: MessagingService) async throws -> Data {
        let key = "\(accountID)|\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        let data = try await messaging.media(accountID: accountID, path: path)
        cache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }
}

extension Image {
    init?(pictureData data: Data) {
        guard let image = PlatformImage(data: data) else { return nil }
        #if os(iOS)
        self.init(uiImage: image)
        #else
        self.init(nsImage: image)
        #endif
    }
}

struct RemotePicture: View {
    let accountID: String
    let media: APIClient.Media
    let messaging: MessagingService
    @State private var data: Data?
    @State private var failed = false
    @State private var enlarged = false

    var body: some View {
        Group {
            if let data, let image = Image(pictureData: data) {
                image.resizable().scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .onTapGesture { enlarged = true }
                    .sheet(isPresented: $enlarged) { PictureViewer(data: data) }
            } else if failed || !media.isImage {
                Label(media.name ?? "Attachment", systemImage: "paperclip").font(.callout).padding(8)
            } else {
                ProgressView().frame(width: 120, height: 90)
            }
        }
        .task {
            guard data == nil, media.isImage else { return }
            do { data = try await MediaCache.shared.data(accountID: accountID, path: media.path, messaging: messaging) } catch { failed = true }
        }
    }
}

struct PictureViewer: View {
    let data: Data
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).padding()
            }
            if let image = Image(pictureData: data) {
                image.resizable().scaledToFit().padding()
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 500)
        #endif
    }
}

// MARK: Inbox

struct InboxRow: View {
    let entry: InboxEntry
    let accountLabel: String
    let showLocal: Bool
    /// The people in the conversation, with contact names where known. A plain value (not a lookup
    /// function) so the row redraws when contact names load.
    let title: String

    var body: some View {
        let c = entry.conversation
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(c.unread > 0 ? Color.accentColor : .clear).frame(width: 9, height: 9).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(c.last_message.created_at, format: .relative(presentation: .named))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                Text(showLocal ? "\(accountLabel) · \(PhoneFormat.display(c.local))" : accountLabel)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(c.unread > 0 ? "unread, " : "")\(preview), \(accountLabel)")
    }

    private var preview: String {
        let m = entry.conversation.last_message
        let text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.isEmpty ? (m.has_media ? "Picture" : "") : text
        return m.direction == "out" ? "You: \(body)" : body
    }
}

struct InboxList: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var messaging: MessagingService
    let open: (ConversationKey) -> Void
    var selection: ConversationKey? = nil

    var body: some View {
        VStack(spacing: 0) {
            if !model.notificationsAllowed && !model.store.accounts.isEmpty {
                HStack(alignment: .top) {
                    Image(systemName: "bell.slash.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notifications are off. New texts won't alert you.").font(.callout)
                        Button("Turn On in Settings") { model.openNotificationSettings() }.font(.callout)
                    }
                    Spacer()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
                .padding([.horizontal, .top], 8)
            }
            inbox
        }
        .refreshable { await messaging.refreshInbox() }
    }

    @ViewBuilder private var inbox: some View {
        Group {
            if messaging.inbox.isEmpty {
                ContentUnavailableView {
                    Label(messaging.refreshing ? "Loading" : "No Messages", systemImage: "message")
                } description: {
                    Text(model.store.accounts.isEmpty ? "Add an account to send and receive texts."
                         : messaging.numbers.values.allSatisfy(\.isEmpty) && !messaging.numbers.isEmpty
                         ? "None of your accounts has a texting number. Ask your administrator." : "Conversations appear here.")
                }
            } else {
                List {
                    if !messaging.unreachable.isEmpty {
                        Label("Some accounts could not be reached. Showing what was last loaded.", systemImage: "wifi.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(messaging.inbox) { entry in
                        Button { open(entry.key) } label: {
                            InboxRow(entry: entry, accountLabel: label(entry.accountID),
                                     showLocal: (messaging.numbers[entry.accountID]?.count ?? 1) > 1,
                                     title: PhoneFormat.title(entry.conversation, name: model.deviceContacts.name(for:)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(selection == entry.key ? Color.accentColor.opacity(0.15) : nil)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func label(_ accountID: String) -> String { model.store.account(id: accountID)?.label ?? "Account" }
}

// MARK: Thread

struct ThreadView: View {
    @ObservedObject var model: PhoneModel
    @StateObject private var thread: ThreadModel
    @State private var draft = ""
    @State private var picture: Data?
    @State private var pickerItem: PhotosPickerItem?
    @State private var importing = false
    @FocusState private var composerFocused: Bool
    private let refreshTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    init(model: PhoneModel, key: ConversationKey) {
        self.model = model
        _thread = StateObject(wrappedValue: ThreadModel(key: key, messaging: model.messaging))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messageList
            Divider()
            composer
        }
        .task(id: thread.key) {
            model.visibleThread = thread.key
            await thread.refresh()
        }
        .onDisappear { if model.visibleThread == thread.key { model.visibleThread = nil } }
        .onReceive(refreshTimer) { _ in Task { await thread.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .softphoneMessageArrived)) { note in
            guard let key = note.object as? ConversationKey, key.local == thread.key.local, key.remote == thread.key.remote else { return }
            Task { await thread.refresh() }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { attach(data) }
                pickerItem = nil
            }
        }
        #if os(macOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { attach(data) }
        }
        #endif
    }

    private func attach(_ data: Data) {
        if let jpeg = PictureEncoder.jpeg(from: data) { picture = jpeg } else { thread.error = "That file is not a picture this app can send." }
    }

    private var title: String {
        model.messaging.inbox.first(where: { $0.key == thread.key })
            .map { PhoneFormat.title($0.conversation, name: model.deviceContacts.name(for:)) }
            ?? model.deviceContacts.name(for: thread.key.remote) ?? PhoneFormat.display(thread.key.remote)
    }

    private var header: some View {
        VStack(spacing: 2) {
            Text(title).font(.headline).lineLimit(1)
            Text("\(model.store.account(id: thread.key.accountID)?.label ?? "") · from \(PhoneFormat.display(thread.key.local))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if thread.hasMore {
                        Button("Load earlier messages") { Task { await thread.loadOlder() } }
                            .font(.caption).padding(.vertical, 6)
                    }
                    if thread.loading { ProgressView().padding() }
                    if let error = thread.error, thread.messages.isEmpty {
                        Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                    ForEach(thread.messages) { message in
                        MessageBubble(message: message, accountID: thread.key.accountID, messaging: model.messaging)
                            .id(message.id)
                    }
                    ForEach(thread.pending) { message in
                        PendingBubble(message: message,
                                      retry: { Task { await thread.retry(message) } },
                                      discard: { thread.discard(message) })
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: thread.messages.last?.id) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: thread.pending.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = thread.error, !thread.messages.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if let picture, let image = Image(pictureData: picture) {
                ZStack(alignment: .topTrailing) {
                    image.resizable().scaledToFill().frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 10))
                    Button { self.picture = nil } label: {
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                    }
                    .buttonStyle(.plain).padding(4)
                    .accessibilityLabel("Remove picture")
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Image(systemName: "photo").font(.title3)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Attach a picture")
                #if os(macOS)
                Button { importing = true } label: { Image(systemName: "paperclip").font(.title3) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Attach a picture file")
                #endif
                TextField("Text message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 18).strokeBorder(.secondary.opacity(0.4)))
                    .focused($composerFocused)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .buttonStyle(.borderless)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && picture == nil)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
        }
        .padding(10)
    }

    private func send() {
        let text = draft, attached = picture
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attached != nil else { return }
        draft = ""
        picture = nil
        Task { await thread.send(text: text, picture: attached) }
    }
}

struct MessageBubble: View {
    let message: APIClient.Message
    let accountID: String
    let messaging: MessagingService

    var body: some View {
        HStack {
            if message.isOutgoing { Spacer(minLength: 50) }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                ForEach(message.media, id: \.self) { media in
                    RemotePicture(accountID: accountID, media: media, messaging: messaging)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .foregroundStyle(message.isOutgoing ? .white : .primary)
                        .background(RoundedRectangle(cornerRadius: 18)
                            .fill(message.isOutgoing ? Color.accentColor : Color.secondary.opacity(0.18)))
                }
                HStack(spacing: 4) {
                    if let date = message.created_at { Text(date, format: .dateTime.month(.abbreviated).day().hour().minute()) }
                    if message.isOutgoing, let status = message.status, status == "failed" || status == "error" {
                        Text("Not delivered").foregroundStyle(.red)
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            if !message.isOutgoing { Spacer(minLength: 50) }
        }
    }
}

struct PendingBubble: View {
    let message: PendingMessage
    let retry: () -> Void
    let discard: () -> Void

    var body: some View {
        HStack {
            Spacer(minLength: 50)
            VStack(alignment: .trailing, spacing: 4) {
                if let picture = message.picture, let image = Image(pictureData: picture) {
                    image.resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 14)).opacity(0.6)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(RoundedRectangle(cornerRadius: 18).fill(Color.accentColor.opacity(0.6)))
                }
                if let failed = message.failed {
                    Text(failed).font(.caption2).foregroundStyle(.red).multilineTextAlignment(.trailing)
                    HStack {
                        Button("Discard", role: .destructive, action: discard)
                        Button("Try Again", action: retry)
                    }
                    .font(.caption)
                } else {
                    Text("Sending…").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: New message

struct NewMessageForm: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var messaging: MessagingService
    let start: (ConversationKey) -> Void
    @State private var accountID = ""
    @State private var local = ""
    @State private var to = ""

    private var senders: [SoftphoneAccount] {
        model.store.accounts.filter { !(messaging.numbers[$0.id] ?? []).isEmpty }
    }

    var body: some View {
        Form {
            if senders.isEmpty {
                Text(messaging.numbers.isEmpty ? "Loading your texting numbers…" : "None of your accounts has a texting number.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("From account", selection: $accountID) {
                    ForEach(senders) { Text($0.label).tag($0.id) }
                }
                let numbers = messaging.numbers[accountID] ?? []
                if numbers.count > 1 {
                    Picker("From number", selection: $local) {
                        ForEach(numbers, id: \.self) { Text(PhoneFormat.display($0)).tag($0) }
                    }
                } else if let only = numbers.first {
                    LabeledContent("From number", value: PhoneFormat.display(only))
                }
                Section {
                    TextField("To: name or number", text: $to)
                        #if os(iOS)
                        .keyboardType(.namePhonePad)
                        .textInputAutocapitalization(.words)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit(next)
                    if let remote = normalizedTo, let name = model.deviceContacts.name(for: remote) {
                        Label(name, systemImage: "person.crop.circle").font(.callout).foregroundStyle(.secondary)
                    }
                    if normalizedTo == nil {
                        ForEach(model.deviceContacts.suggestions(for: to)) { entry in
                            Button { to = entry.number } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name).foregroundStyle(.primary)
                                    Text(entry.label.isEmpty ? entry.number : "\(entry.label) · \(entry.number)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("Next", action: next).disabled(normalizedTo == nil || local.isEmpty)
            }
        }
        .task {
            if messaging.numbers.isEmpty { await messaging.loadNumbers() }
            choose()
            await model.deviceContacts.loadIfStale()
        }
        .onChange(of: accountID) { _, _ in local = messaging.numbers[accountID]?.first ?? "" }
        .onChange(of: messaging.numbers) { _, _ in choose() }
    }

    private func choose() {
        guard accountID.isEmpty || !senders.contains(where: { $0.id == accountID }) else { return }
        let last = model.store.lastUsedAccountID
        accountID = senders.first(where: { $0.id == last })?.id ?? senders.first?.id ?? ""
        local = messaging.numbers[accountID]?.first ?? ""
    }

    /// A typed or picked number as E.164; names don't count until a contact is picked.
    private var normalizedTo: String? {
        to.contains(where: \.isLetter) ? nil : PhoneFormat.e164(to)
    }

    private func next() {
        guard let remote = normalizedTo, !local.isEmpty else { return }
        start(ConversationKey(accountID: accountID, local: local, remote: remote))
    }
}
