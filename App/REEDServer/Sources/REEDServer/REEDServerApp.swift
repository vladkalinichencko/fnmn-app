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
    private static let markRadius: CGFloat = 7.5
    private static let cachedImages: [MenuBarIconKind: NSImage] = [
        .idle: makeImage(for: .idle),
        .active: makeImage(for: .active),
        .attention: makeImage(for: .attention),
    ]

    static func image(for kind: MenuBarIconKind) -> NSImage {
        cachedImages[kind] ?? makeImage(for: kind)
    }

    private static func makeImage(for kind: MenuBarIconKind) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let circleRect = CGRect(
                x: center.x - markRadius,
                y: center.y - markRadius,
                width: markRadius * 2,
                height: markRadius * 2
            )

            let softAlpha: CGFloat = 1.0 - (0x24 / 255.0)
            context.saveGState()
            context.addEllipse(in: circleRect)
            context.clip()
            let colors = [
                CGColor(gray: 0.0, alpha: 1.0),
                CGColor(gray: 0.0, alpha: softAlpha),
                CGColor(gray: 0.0, alpha: 1.0),
                CGColor(gray: 0.0, alpha: softAlpha),
            ] as CFArray
            let locations: [CGFloat] = [0.10, 0.48, 0.49, 0.90]
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceGray(),
                colors: colors,
                locations: locations
            ) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: center.x, y: circleRect.maxY),
                    end: CGPoint(x: center.x, y: circleRect.minY),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            context.restoreGState()

            switch kind {
            case .idle:
                break
            case .active:
                drawBadgeDot(
                    in: context,
                    center: CGPoint(x: rect.maxX - 3.0, y: rect.minY + 3.0),
                    radius: 2.3
                )
            case .attention:
                drawBadgeDot(
                    in: context,
                    center: CGPoint(x: rect.maxX - 3.0, y: rect.maxY - 3.0),
                    radius: 2.6
                )
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawBadgeDot(in context: CGContext, center: CGPoint, radius: CGFloat) {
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
        context.setFillColor(CGColor(gray: 0.0, alpha: 1.0))
        context.fillEllipse(in: dotRect)
        context.restoreGState()
    }
}
