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
            Image(nsImage: CompanionMenuBarIcon.image(for: ServerSelectors.menuBarIconKind(for: coordinator.state)))
                .accessibilityLabel(ServerSelectors.statusTitle(for: coordinator.state))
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
        .offline: makeImage(for: .offline),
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
            let alphaScale: CGFloat = kind == .offline ? 0.45 : 1.0
            let circleRect = CGRect(
                x: center.x - markRadius,
                y: center.y - markRadius,
                width: markRadius * 2,
                height: markRadius * 2
            )

            context.saveGState()
            context.addEllipse(in: circleRect)
            context.clip()
            let colors = [
                CGColor(gray: 0.60, alpha: 0.90 * alphaScale),
                CGColor(gray: 0.84, alpha: 0.65 * alphaScale),
                CGColor(gray: 0.48, alpha: 0.85 * alphaScale),
                CGColor(gray: 0.30, alpha: 0.95 * alphaScale),
            ] as CFArray
            let locations: [CGFloat] = [0.08, 0.50, 0.51, 0.92]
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
            case .idle, .offline:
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
        image.isTemplate = false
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
        context.setFillColor(CGColor(gray: 0.90, alpha: 1))
        context.fillEllipse(in: dotRect)
        context.setStrokeColor(CGColor(gray: 0.25, alpha: 0.7))
        context.setLineWidth(0.5)
        context.strokeEllipse(in: dotRect.insetBy(dx: 0.25, dy: 0.25))
        context.restoreGState()
    }
}
