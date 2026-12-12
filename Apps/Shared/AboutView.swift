import SwiftUI

/// Version, licence and where to get the source: AGPLv3 requires offering the source to every user.
struct AboutView: View {
    static let sourceURL = URL(string: "https://github.com/lacavatech/lts-phone")!
    static let licenseURL = URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!
    static let linphoneSourceURL = URL(string: "https://gitlab.linphone.org/BC/public/linphone-sdk/-/tree/5.5.47")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: version)
                Text("LTS Phone is free software: you can redistribute and modify it under the GNU Affero General Public License, version 3 or later. It comes with no warranty.")
                    .font(.callout)
                Link("Source code", destination: Self.sourceURL)
                Link("GNU AGPL v3 licence", destination: Self.licenseURL)
            }
            Section("Includes") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Linphone SDK 5.5.47").font(.headline)
                    Text("© Belledonne Communications. GNU AGPL v3.").font(.callout).foregroundStyle(.secondary)
                    Link("Linphone SDK source", destination: Self.linphoneSourceURL).font(.callout)
                }
            }
            Section {
                Text("© 2026 LaCava Technology Solutions").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 420, height: 420)
        #endif
    }
}
