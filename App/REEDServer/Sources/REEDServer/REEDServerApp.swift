import AppKit
import REEDServerCore
import SwiftUI

@MainActor
final class REEDServerAppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = ServerCoordinator(port: LiveServerControlAdapter())

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        coordinator.bootstrapOnLaunch()
    }
}

@main
struct REEDServerApp: App {
    @NSApplicationDelegateAdaptor(REEDServerAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            ServerMenuView(coordinator: appDelegate.coordinator)
        } label: {
            Image(nsImage: CompanionMenuBarIcon.image(for: ServerSelectors.menuBarIconKind(for: appDelegate.coordinator.state)))
                .accessibilityLabel(ServerSelectors.statusTitle(for: appDelegate.coordinator.state))
        }
        .menuBarExtraStyle(.window)
    }
}

enum CompanionMenuBarIcon {
    private static let canvasSize = NSSize(width: 18, height: 18)
    private static let markInset: CGFloat = 1.5
    private static let darkAppearanceImage = loadAsset(pngName: "menubar-white", svgName: "menu bar icon white")
    private static let lightAppearanceImage = loadAsset(pngName: "menubar-inverted", svgName: "menu bar icon inverted")
    private static let cachedImages: [MenuBarIconKind: NSImage] = [
        .idle: makeImage(for: .idle),
        .active: makeImage(for: .active),
        .attention: makeImage(for: .attention),
    ]

    static func image(for kind: MenuBarIconKind) -> NSImage {
        cachedImages[kind] ?? makeImage(for: kind)
    }

    private static func loadAsset(pngName: String, svgName: String) -> NSImage? {
        if let pngURL = Bundle.main.url(forResource: pngName, withExtension: "png"),
           let image = NSImage(contentsOf: pngURL) {
            return image
        }
        if let svgURL = Bundle.main.url(forResource: svgName, withExtension: "svg"),
           let image = NSImage(contentsOf: svgURL) {
            return image
        }
        return nil
    }

    private static func isDarkMenuBar() -> Bool {
        let match = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight])
        return match == .darkAqua || match == .vibrantDark
    }

    private static func makeImage(for kind: MenuBarIconKind) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            let isDark = isDarkMenuBar()
            let drawRect = rect.insetBy(dx: markInset, dy: markInset)
            let asset = isDark ? darkAppearanceImage : lightAppearanceImage
            if let asset {
                asset.draw(in: drawRect)
            } else {
                context.setFillColor(CGColor(gray: isDark ? 1.0 : 0.0, alpha: 1.0))
                context.fillEllipse(in: drawRect)
            }

            let dotColor = CGColor(gray: isDark ? 1.0 : 0.0, alpha: 1.0)
            switch kind {
            case .idle:
                break
            case .active:
                drawBadgeDot(
                    in: context,
                    center: CGPoint(x: rect.maxX - 3.0, y: rect.minY + 3.0),
                    radius: 2.3,
                    color: dotColor
                )
            case .attention:
                drawBadgeDot(
                    in: context,
                    center: CGPoint(x: rect.maxX - 3.0, y: rect.maxY - 3.0),
                    radius: 2.6,
                    color: dotColor
                )
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func drawBadgeDot(in context: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
        let dotRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let cutoutRadius = radius + 1.1
        context.saveGState()
        context.setBlendMode(.clear)
        context.fillEllipse(
            in: CGRect(
                x: center.x - cutoutRadius,
                y: center.y - cutoutRadius,
                width: cutoutRadius * 2,
                height: cutoutRadius * 2
            )
        )
        context.setBlendMode(.normal)
        context.setFillColor(color)
        context.fillEllipse(in: dotRect)
        context.restoreGState()
    }
}
