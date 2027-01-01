import AppKit
import Foundation

enum ServerDesktopAdapter {
    static func copyToPasteboard(_ text: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    static func openInWorkspace(_ target: URL) async -> Bool {
        await MainActor.run {
            NSWorkspace.shared.open(target)
        }
    }
}
