import Foundation
import UIKit

enum ClipboardAdapter {
    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    static func copy(_ url: URL) {
        UIPasteboard.general.url = url
    }

    static func copiedURLString() -> String {
        UIPasteboard.general.url?.absoluteString ?? ""
    }
}
