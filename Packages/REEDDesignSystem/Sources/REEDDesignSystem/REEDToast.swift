import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

public struct REEDToast: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let message: String
    public let systemImage: String?
    public let tone: REEDNoticeTone
    public let duration: Duration

    public init(
        id: UUID = UUID(),
        message: String,
        systemImage: String? = nil,
        tone: REEDNoticeTone = .info,
        duration: Duration = .seconds(2.8)
    ) {
        self.id = id
        self.message = message
        self.systemImage = systemImage
        self.tone = tone
        self.duration = duration
    }
}

public struct REEDToastOverlay: View {
    public let toast: REEDToast?
    public var bottomOffset: CGFloat = 0
    public let onDismiss: () -> Void
    @State private var dragOffsetY: CGFloat = 0

    public init(
        toast: REEDToast?,
        bottomOffset: CGFloat = 0,
        onDismiss: @escaping () -> Void
    ) {
        self.toast = toast
        self.bottomOffset = bottomOffset
        self.onDismiss = onDismiss
    }

    public var body: some View {
        Group {
            if let toast {
                pill(for: toast)
                    .offset(y: max(dragOffsetY, 0))
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { value in
                                dragOffsetY = value.translation.height
                            }
                            .onEnded { value in
                                if value.translation.height > 20 {
                                    dragOffsetY = 0
                                    onDismiss()
                                } else {
                                    withAnimation(REEDMotion.snappy) {
                                        dragOffsetY = 0
                                    }
                                }
                            }
                    )
                    .onTapGesture(perform: onDismiss)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        let expectedID = toast.id
                        try? await Task.sleep(for: toast.duration)
                        guard !Task.isCancelled else {
                            return
                        }
                        if self.toast?.id == expectedID {
                            onDismiss()
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.bottom, REEDSpacing.sm + bottomOffset)
        .animation(REEDMotion.snappy, value: toast)
        .onChange(of: toast?.id) { _, newID in
            if newID != nil, let toast {
                notify(toast)
            }
        }
    }

    private func pill(for toast: REEDToast) -> some View {
        HStack(spacing: REEDSpacing.sm) {
            if let systemImage = toast.systemImage {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(toast.tone == .error ? REEDColor.destructive : .primary)
            }
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.trailing, REEDSpacing.xs)
        .reedSurface(.floatingCapsule)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }

    private func notify(_ toast: REEDToast) {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: toast.message)
        if toast.tone == .error {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.error)
        } else {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
        }
        #endif
    }
}
