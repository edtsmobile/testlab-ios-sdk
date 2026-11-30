# TestlabSDK

The TestLab iOS capture SDK. Embedded in a QA build of an iOS app, it captures the app's API
traffic, app logs, crashes, user actions and screenshots, shows them in an on-device overlay, and
streams them to a paired TestLab desktop.

- iOS 13 or later, Swift 5.9 / Xcode 15 or later
- Swift Package Manager, no other dependencies

## Install

In Xcode: **File → Add Package Dependencies…**, enter `https://github.com/edtsmobile/testlab-ios-sdk`, and pick
**Up to Next Minor Version** from `0.1.0`. Add the `TestlabSDK` product to your **QA target
only** (see "Keep it out of production" below).

In a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/edtsmobile/testlab-ios-sdk", from: "0.1.0")
],
targets: [
    .target(name: "MyAppQA", dependencies: [
        .product(name: "TestlabSDK", package: "testlab-ios-sdk")
    ])
]
```

## Start

UIKit, in the app delegate:

```swift
import TestlabSDK

func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    TestlabSDK.start(config: TestlabSDKConfig(mode: .overlay))
    return true
}
```

SwiftUI:

```swift
import TestlabSDK

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().testlabSDK(config: TestlabSDKConfig(mode: .overlay))
        }
    }
}
```

`start` is idempotent. Use `.headless` instead of `.overlay` to capture without any on-device UI.

## Info.plist

Pairing with the desktop scans a QR code, so the host needs a camera usage description:

```xml
<key>NSCameraUsageDescription</key>
<string>Scan the TestLab desktop's QR code to pair this device.</string>
```

## Keep it out of production

SwiftPM cannot link a package for Debug only. Give the app a QA target (or scheme) that depends on
`TestlabSDK` and defines a compilation condition such as `QA_TOOLS`; the production target has
neither and ships no TestlabSDK code. Guard every use:

```swift
#if QA_TOOLS
import TestlabSDK
#endif

#if QA_TOOLS
TestlabSDK.start(config: TestlabSDKConfig(mode: .overlay))
#endif
```

## Main API

| Call | What it does |
|---|---|
| `TestlabSDK.start(config:)` | Starts capture (and the overlay in `.overlay` mode) |
| `TestlabSDK.pauseCapture()` / `resumeCapture()` / `isCapturePaused` | Pause and resume capture |
| `TestlabSDK.captureScreenshot(completion:)` | Saves a screenshot to the capture library |
| `TestlabSDK.startRecording()` / `stopRecording(completion:)` | Manual screen recording |
| `TestlabSDK.pair(payload:)` / `unpair()` / `isPaired` | Pair with a desktop from a QR payload |
| `TestlabSDK.submitBugReport(...)` | Files a bug report with its evidence |
| `TestlabSDK.setThemeMode(_:)` | Light, dark or system overlay theme |
| `TestlabSDK.deviceId` | This device's stable ID |

## Upgrading from QASDK

Release 0.1.0 is the first TestlabSDK release and renames the SDK. Replace `import QASDK` with `import TestlabSDK`, `QASDK.` with
`TestlabSDK.`, `QASDKConfig` / `QASDKMode` / `QASDKThemeMode` with their `TestlabSDK…` names, and
`.qaSDK(config:)` with `.testlabSDK(config:)`. The SDK's stored data moved to new keys, so a device
that updates starts unpaired, with a new device ID and no earlier sessions.

## Fonts

The overlay uses IBM Plex Sans and IBM Plex Mono, bundled under the SIL Open Font License
(`Sources/TestlabSDK/Resources/Fonts/*-OFL.txt`).
