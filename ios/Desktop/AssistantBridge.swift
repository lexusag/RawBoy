import Combine
import Foundation

/**
 * Connects `DesktopModel` to `AssistantServer` and `AssistantHandler`, starting or stopping the Unix
 * socket as the *Let Claude edit* preference changes. Compiled into `RawBoyDesktop` only.
 */
@MainActor
final class AssistantBridge: ObservableObject, AssistantHost {
    private unowned let desktop: DesktopModel
    private var server: AssistantServer?
    private var handler: AssistantHandler?
    private var defaultsObserver: AnyCancellable?

    @Published private(set) var listening = false
    @Published private(set) var lastError: String?

    init(desktop: DesktopModel) {
        self.desktop = desktop
        self.handler = AssistantHandler(host: self)
        self.defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncFromPreferences()
            }
        syncFromPreferences()
    }

    var instanceID: String { String(getpid()) }
    var modeName: String { desktop.mode.rawValue }
    var videoModel: VideoEditorModel { desktop.video }
    var describeModelInstalled: Bool { false }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
    }

    func syncFromPreferences() {
        let enabled = UserDefaults.standard.bool(forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
    }

    func stop() {
        server?.stop()
        server = nil
        listening = false
    }

    private func apply(enabled: Bool) {
        if enabled && AssistantPreferences.available {
            guard server == nil else { return }
            guard let handler else { return }
            let srv = AssistantServer { request in
                handler.handle(request)
            }
            do {
                try srv.start()
                server = srv
                listening = true
                lastError = nil
            } catch {
                listening = false
                lastError = error.localizedDescription
            }
        } else {
            stop()
            lastError = nil
        }
    }
}
