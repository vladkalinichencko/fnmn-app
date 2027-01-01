import CardSurface
import REEDDesignSystem
import SwiftUI

extension View {
    func appRefresh(title: String) -> some View {
        modifier(AppRefresh(title: title))
    }
}

private struct AppRefresh: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Environment(AppSyncPort.self) private var lifecycle
    let title: String

    func body(content: Content) -> some View {
        content
            .refreshable {
                await lifecycle.sync()
            }
            .modifier(
                LeadingNavigationTitle(title: title) {
                    syncIndicator
                }
            )
    }

    @ViewBuilder
    private var syncIndicator: some View {
        if library.hasActiveTransfer {
            ProgressView()
                #if targetEnvironment(macCatalyst)
                .controlSize(.small)
                #else
                .controlSize(.regular)
                #endif
                .progressViewStyle(REEDGraySpinner())
        } else if case let .waiting(pending) = library.syncState {
            Button {
                lifecycle.requestSync()
            } label: {
                CloudStatusIcon(label: "Waiting for \(pending) iCloud files")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Retry downloading waiting iCloud files")
        }
    }
}
