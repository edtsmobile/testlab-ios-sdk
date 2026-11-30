#if canImport(SwiftUI)
import SwiftUI

/// SwiftUI integration.
///
/// A thin front door onto the same `TestlabSDKCore` the UIKit entry point uses — it starts the SDK
/// and nothing more. It deliberately does **not** wrap, host, or re-parent the content it is
/// applied to: the overlay lives in its own `UIWindow`, so the host never relayouts, wraps its
/// root view, or subclasses an SDK type (FR-049b).
///
/// ```swift
/// @main
/// struct SampleApp: App {
///     var body: some Scene {
///         WindowGroup {
///             ContentView().testlabSDK(config: TestlabSDKConfig())
///         }
///     }
/// }
/// ```
///
/// `TestlabSDK.start(config:)` from an `App` initialiser is equivalent and equally supported.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
extension View {

    /// Starts the QA SDK when this view first appears.
    ///
    /// - Parameter config: the host-facing configuration. Defaults to overlay mode.
    /// - Returns: the view, structurally unchanged.
    public func testlabSDK(config: TestlabSDKConfig = TestlabSDKConfig()) -> some View {
        modifier(TestlabSDKStartModifier(config: config))
    }
}

/// Starts the SDK on first appearance.
///
/// `onAppear` can fire more than once (tab switches, navigation pops). `TestlabSDKCore.start` is
/// idempotent, so repeat calls are no-ops rather than reconfigurations — the guarantee that
/// makes this modifier safe to attach anywhere in the hierarchy.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private struct TestlabSDKStartModifier: ViewModifier {

    let config: TestlabSDKConfig

    func body(content: Content) -> some View {
        content.onAppear {
            TestlabSDK.start(config: config)
        }
    }
}
#endif
