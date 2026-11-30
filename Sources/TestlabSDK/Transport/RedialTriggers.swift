import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

/// The two moments a connection waiting out its backoff should dial at once (ios-157, Android
/// `5bfadf4`): the network coming back, or changing, and the host app returning to the
/// foreground. A phone that slept or changed Wi-Fi has most likely lost its route at exactly these
/// points, and the next scheduled retry could be up to 15 s away.
///
/// It only signals. Whether a dial is owed is the transport's call (`redialIfWaiting`).
final class RedialTriggers {

    private let monitor = NWPathMonitor()
    private var foregroundObserver: NSObjectProtocol?

    init(queue: DispatchQueue = DispatchQueue(label: "com.testlabsdk.transport.path", qos: .utility),
         onTrigger: @escaping () -> Void) {
        // The first update arrives at once with the current path; it is harmless, because a
        // connection that is not waiting to retry ignores the signal.
        monitor.pathUpdateHandler = { path in
            if path.status == .satisfied { onTrigger() }
        }
        monitor.start(queue: queue)
        #if canImport(UIKit)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { _ in onTrigger() }
        #endif
    }

    deinit {
        monitor.cancel()
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
