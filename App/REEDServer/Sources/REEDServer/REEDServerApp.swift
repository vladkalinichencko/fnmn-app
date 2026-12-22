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
                .renderingMode(.template)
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
            let peakAlpha: CGFloat = kind == .offline ? 0.38 : 1.0
            drawSemicircleGradient(
                in: context,
                center: center,
                radius: markRadius,
                startAngle: 0,
                endAngle: .pi,
                gradientStart: CGPoint(x: center.x, y: center.y + markRadius),
                gradientEnd: CGPoint(x: center.x, y: center.y),
                peakAlpha: peakAlpha
            )
            drawSemicircleGradient(
                in: context,
                center: center,
                radius: markRadius,
                startAngle: .pi,
                endAngle: .pi * 2,
                gradientStart: CGPoint(x: center.x, y: center.y),
                gradientEnd: CGPoint(x: center.x, y: center.y - markRadius),
                peakAlpha: peakAlpha
            )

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
        image.isTemplate = true
        return image
    }

    private static func drawSemicircleGradient(
        in context: CGContext,
        center: CGPoint,
        radius: CGFloat,
        startAngle: CGFloat,
        endAngle: CGFloat,
        gradientStart: CGPoint,
        gradientEnd: CGPoint,
        peakAlpha: CGFloat
    ) {
        context.saveGState()
        context.beginPath()
        context.move(to: center)
        context.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        context.closePath()
        context.clip()

        let colorSpace = CGColorSpaceCreateDeviceGray()
        let colors = [
            CGColor(gray: 0, alpha: 0),
            CGColor(gray: 0, alpha: peakAlpha),
        ] as CFArray
        let locations: [CGFloat] = [0, 1]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            context.drawLinearGradient(
                gradient,
                start: gradientStart,
                end: gradientEnd,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        context.restoreGState()
    }

    private static func drawBadgeDot(in context: CGContext, center: CGPoint, radius: CGFloat) {
        let cutoutRadius = radius + 1.2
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
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillEllipse(
            in: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        )
        context.restoreGState()
    }
}
