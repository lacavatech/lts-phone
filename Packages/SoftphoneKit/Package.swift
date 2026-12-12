// swift-tools-version:5.9
import PackageDescription

// SoftphoneCore: accounts, enrollment, API client, Keychain. No SIP, so it tests fast anywhere.
// SoftphoneKit: the SIP engine on top of Linphone, shared by the iOS and macOS apps.
let package = Package(
    name: "SoftphoneKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SoftphoneCore", targets: ["SoftphoneCore"]),
        .library(name: "SoftphoneKit", targets: ["SoftphoneKit"]),
    ],
    dependencies: [
        // Built by scripts/fetch-linphone-sdk.sh (not in git).
        .package(path: "../../Vendor/LinphoneSDK"),
    ],
    targets: [
        .target(name: "SoftphoneCore"),
        .target(name: "SoftphoneKit", dependencies: [
            "SoftphoneCore",
            .product(name: "linphonesw", package: "LinphoneSDK"),
        ]),
        .testTarget(name: "SoftphoneCoreTests", dependencies: ["SoftphoneCore"]),
        .testTarget(name: "SoftphoneKitTests", dependencies: ["SoftphoneKit"]),
    ]
)
