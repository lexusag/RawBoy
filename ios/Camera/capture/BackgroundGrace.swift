import UIKit

/**
 * One UIKit background task, ended once: the few extra seconds iOS gives a camera that was sent to the background
 * (a lock, a call) in the middle of a burst, so its frames are merged and put on disk instead of lost. Ended by `end()`
 * when the work is safe, or by the system when the time runs out (calling both ends it once).
 */
@MainActor
final class BackgroundGrace {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
