import Foundation
import ObjectiveC.runtime

/// Installs and removes `TrafficInterceptor`.
///
/// Two mechanisms are needed, because one does not cover the other's traffic:
///
/// 1. `URLProtocol.registerClass` reaches `URLSession.shared` and `NSURLConnection`.
/// 2. **Sessions built from a configuration ignore the global registry entirely** — they honour
///    only their own `protocolClasses`. Since `URLSession(configuration: .default)` is how most
///    apps and nearly every third-party SDK create a session, registration alone would capture
///    almost nothing in a real host app. So the `default`/`ephemeral` configuration getters are
///    swizzled to prepend the interceptor.
///
/// Swizzling the *configuration* is deliberately narrower than swizzling `URLSession` itself,
/// which R5 rejected as fragile and ABI-risky: this touches one documented property on a
/// factory method, and the interceptor is prepended rather than replacing what is there.
enum TrafficCapture {

    private static let lock = NSLock()
    private static var isInstalled = false
    private static var isConfigurationSwizzled = false

    /// Idempotent. `TestlabSDK.start` is itself idempotent, but a host that stops and restarts
    /// capture must not end up with the interceptor registered twice.
    static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !isInstalled else { return }

        URLProtocol.registerClass(TrafficInterceptor.self)
        swizzleConfigurationIfNeeded()
        isInstalled = true
    }

    static func uninstall() {
        lock.lock()
        defer { lock.unlock() }
        guard isInstalled else { return }

        URLProtocol.unregisterClass(TrafficInterceptor.self)
        // The configuration swizzle is deliberately NOT undone. Un-swizzling is only safe if
        // nothing else swizzled the same method in between, and getting that wrong corrupts the
        // host's networking. `TrafficInterceptor.canInit` already returns false when the SDK is
        // not started, so leaving it in place captures nothing.
        isInstalled = false
    }

    static var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInstalled
    }

    /// Caller must hold `lock`.
    private static func swizzleConfigurationIfNeeded() {
        guard !isConfigurationSwizzled else { return }
        isConfigurationSwizzled = true

        exchange(
            original: #selector(getter: URLSessionConfiguration.default),
            replacement: #selector(getter: URLSessionConfiguration.qa_defaultConfiguration)
        )
        exchange(
            original: #selector(getter: URLSessionConfiguration.ephemeral),
            replacement: #selector(getter: URLSessionConfiguration.qa_ephemeralConfiguration)
        )
    }

    private static func exchange(original: Selector, replacement: Selector) {
        let cls: AnyClass = URLSessionConfiguration.self
        guard let originalMethod = class_getClassMethod(cls, original),
              let replacementMethod = class_getClassMethod(cls, replacement) else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }
}

extension URLSessionConfiguration {

    /// After the exchange, calling this selector invokes the *original* `default` getter — so
    /// this reads as recursion but is not.
    @objc class var qa_defaultConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.qa_defaultConfiguration
        configuration.qa_prependInterceptor()
        return configuration
    }

    @objc class var qa_ephemeralConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.qa_ephemeralConfiguration
        configuration.qa_prependInterceptor()
        return configuration
    }

    /// Prepends rather than replaces: a host or third-party SDK may have its own `URLProtocol`
    /// registered, and dropping it would break their networking to observe it.
    fileprivate func qa_prependInterceptor() {
        var classes = protocolClasses ?? []
        guard !classes.contains(where: { $0 == TrafficInterceptor.self }) else { return }
        classes.insert(TrafficInterceptor.self, at: 0)
        protocolClasses = classes
    }
}
