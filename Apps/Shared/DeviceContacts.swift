import Contacts
import Foundation

/// The device's own address book, read only for the directory. Nothing here leaves the device.
@MainActor
final class DeviceContacts: ObservableObject {
    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let label: String
        let number: String
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var status = CNContactStore.authorizationStatus(for: .contacts)
    @Published private(set) var loading = false
    /// Number key (see `key(_:)`) => contact name, for showing names in Messages.
    @Published private(set) var names: [String: String] = [:]
    private var loadedAt: Date?
    private var changes: NSObjectProtocol?

    init() {
        // Reload when the address book changes (edited here, or synced from another device).
        changes = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.loadedAt = nil; await self?.load() }
        }
    }

    /// The same number however it is written: digits only, US numbers without the leading 1.
    nonisolated static func key(_ number: String) -> String? {
        var digits = number.filter { $0.isASCII && $0.isNumber }
        if digits.count == 11, digits.hasPrefix("1") { digits.removeFirst() }
        return digits.count >= 7 ? digits : nil
    }

    /// The contact's name for a phone number, if it is in the address book.
    func name(for number: String) -> String? {
        Self.key(number).flatMap { names[$0] }
    }

    /// Contacts whose name or number matches what was typed, for picking a recipient.
    func suggestions(for query: String, limit: Int = 8) -> [Entry] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        let digits = text.filter(\.isNumber)
        return Array(entries.lazy.filter { entry in
            entry.name.localizedCaseInsensitiveContains(text)
                || (digits.count >= 3 && entry.number.filter(\.isNumber).contains(digits))
        }.prefix(limit))
    }

    /// Load if never loaded or older than a few minutes; never asks for permission.
    func loadIfStale() async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 300 { return }
        await load()
    }

    var canRead: Bool {
        if status == .authorized { return true }
        #if os(iOS)
        if #available(iOS 18.0, *), status == .limited { return true }
        #endif
        return false
    }

    var undecided: Bool { status == .notDetermined }

    func requestAccess() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        status = CNContactStore.authorizationStatus(for: .contacts)
        await load()
    }

    func load() async {
        #if DEBUG
        if Demo.isOn { // made-up contacts; the real address book is never read in demo mode
            status = .authorized
            entries = Demo.deviceContacts.map { Entry(id: $0.number, name: $0.name, label: "mobile", number: $0.number) }
            names = Dictionary(entries.compactMap { e in Self.key(e.number).map { ($0, e.name) } }, uniquingKeysWith: { a, _ in a })
            loadedAt = Date()
            return
        }
        #endif
        status = CNContactStore.authorizationStatus(for: .contacts)
        guard canRead, !loading else { return }
        loading = true
        defer { loading = false }
        entries = await Task.detached(priority: .userInitiated) { Self.read() }.value
        var names: [String: String] = [:]
        for entry in entries {
            if let key = Self.key(entry.number), names[key] == nil { names[key] = entry.name }
        }
        self.names = names
        loadedAt = Date()
    }

    /// Address book sources that are not the user's own contacts: people the system has only seen in
    /// Mail and Messages ("Other Known", "Recents") or Siri suggestions.
    nonisolated static let excludedSources: Set<String> = ["other known", "recents", "siri found in apps"]

    nonisolated static func isExcluded(_ name: String) -> Bool {
        excludedSources.contains(name.trimmingCharacters(in: .whitespaces).lowercased())
    }

    nonisolated private static func read() -> [Entry] {
        let store = CNContactStore()
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                    CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        // Real address books only: local, iCloud/CardDAV and Exchange, minus the excluded sources.
        let containers = ((try? store.containers(matching: nil)) ?? [])
            .filter { $0.type != .unassigned && !isExcluded($0.name) }
        // Some sources show up as groups instead: leave out their members.
        var excludedMembers = Set<String>()
        for group in (try? store.groups(matching: nil)) ?? [] where isExcluded(group.name) {
            let members = try? store.unifiedContacts(matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier),
                                                     keysToFetch: [])
            excludedMembers.formUnion(members?.map(\.identifier) ?? [])
        }

        var entries: [Entry] = []
        var seen = Set<String>()
        for container in containers {
            let request = CNContactFetchRequest(keysToFetch: keys)
            request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
            try? store.enumerateContacts(with: request) { contact, _ in
                guard !excludedMembers.contains(contact.identifier) else { return }
                let person = "\(contact.givenName) \(contact.familyName)".trimmingCharacters(in: .whitespaces)
                let name = person.isEmpty ? contact.organizationName : person
                for (index, phone) in contact.phoneNumbers.enumerated() {
                    let number = phone.value.stringValue
                    // The same person can be in more than one address book.
                    guard seen.insert(name.lowercased() + "|" + number.filter(\.isNumber)).inserted else { continue }
                    let label = phone.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? ""
                    entries.append(Entry(id: "\(contact.identifier)#\(index)", name: name.isEmpty ? number : name,
                                         label: label, number: number))
                }
            }
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
