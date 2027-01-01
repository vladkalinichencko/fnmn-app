import AppKit
import REEDServerCore

@MainActor
final class REEDServerAppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = ServerCoordinator(port: LiveServerControlAdapter())

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        coordinator.bootstrapOnLaunch()
    }
}
