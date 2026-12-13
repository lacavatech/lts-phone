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
        status = CNContactStore.authorizationStatus(for: .contacts)
        guard canRead, !loading else { return }
        loading = true
        defer { loading = false }
        entries = await Task.detached(priority: .userInitiated) { Self.read() }.value
    }

    nonisolated private static func read() -> [Entry] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                    CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        var entries: [Entry] = []
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let person = "\(contact.givenName) \(contact.familyName)".trimmingCharacters(in: .whitespaces)
            let name = person.isEmpty ? contact.organizationName : person
            for (index, phone) in contact.phoneNumbers.enumerated() {
                let label = phone.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? ""
                entries.append(Entry(id: "\(contact.identifier)#\(index)", name: name.isEmpty ? phone.value.stringValue : name,
                                     label: label, number: phone.value.stringValue))
            }
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
