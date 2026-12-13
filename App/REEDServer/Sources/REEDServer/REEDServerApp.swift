import AppKit
import REEDServerCore
import SwiftUI

final class REEDServerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}

@main
struct REEDServerApp: App {
    @NSApplicationDelegateAdaptor(REEDServerAppDelegate.self) private var appDelegate
    @State private var coordinator = ServerCoordinator(port: LiveServerControlAdapter())

    var body: some Scene {
        MenuBarExtra {
            ServerMenuView(coordinator: coordinator)
        } label: {
            Image(systemName: ServerSelectors.menuBarSymbolName(for: coordinator.state))
                .accessibilityLabel(ServerSelectors.statusTitle(for: coordinator.state))
        }
        .menuBarExtraStyle(.window)
    }
}
