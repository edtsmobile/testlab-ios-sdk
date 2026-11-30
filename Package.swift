// swift-tools-version: 5.9
import PackageDescription

// TestlabSDK — the embeddable iOS capture SDK (project 3 of 4).
// Builds, tests and releases on its own: no dependency on the desktop, backend, or
// Android SDK (FR-000, SC-018). A host app integrates it by adding this package and
// calling TestlabSDK.start — no source vendoring, no build-system change (FR-000b, TC-005).
let package = Package(
    name: "TestlabSDK",
    // iOS 13 is the floor (FR-050) and is deliberately old, so an SDK version requirement
    // is never why a host app cannot integrate. Raising it is a MAJOR bump (FR-050c).
    platforms: [
        .iOS(.v13),
        // macOS is **not a shipping platform** — the SDK targets iOS. It is declared only
        // because `swift build` / `swift test` compile for the host (the 2026-08-03 verification
        // Decision), and without a floor SwiftPM assumes macOS 10.13 for availability checking,
        // which rejects `URLSessionWebSocketTask` (10.15+) even though nothing on iOS 13 has a
        // problem with it. 10.15 is the macOS contemporary of iOS 13, so this changes nothing
        // about what a host app may run: the iOS floor above is untouched (FR-050, FR-050c).
        .macOS(.v10_15)
    ],
    products: [
        .library(name: "TestlabSDK", targets: ["TestlabSDK"])
    ],
    targets: [
        .target(
            name: "TestlabSDK",
            // IBM Plex Sans and Mono, the design file's two faces (ios-dp-012, ios-dp-015), with their
            // OFL licences.
            resources: [.copy("Resources/Fonts")]
        ),
    ]
)
