import SwiftUI

extension View {
    func appRefresh(title: String) -> some View {
        modifier(AppRefresh(title: title))
    }
}

private struct AppRefresh: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Environment(DigestModel.self) private var digests
    let title: String

    func body(content: Content) -> some View {
        content
            .refreshable {
                await library.syncWithOtherDevices()
                await digests.sync(folder: library.cloudFolder)
            }
            .toolbarTitleDisplayMode(.automatic)
            .toolbar {
                #if targetEnvironment(macCatalyst)
                ToolbarItem(placement: .navigation) {
                    syncIndicator
                }
                .sharedBackgroundVisibility(.hidden)
                #else
                ToolbarItem(placement: .largeTitle) {
                    HStack(spacing: 10) {
                        Text(title)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(1)
                        syncIndicator
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                #endif
            }
    }

    @ViewBuilder
    private var syncIndicator: some View {
        if library.syncState == .syncing || digests.syncState == .syncing {
            ProgressView()
                #if targetEnvironment(macCatalyst)
                .controlSize(.small)
                #else
                .controlSize(.regular)
                #endif
                .progressViewStyle(GraySpinner())
        } else if case let .waiting(pending) = library.syncState {
            CloudStatusIcon(label: "Waiting for \(pending) iCloud files")
        } else if !digests.pendingDownloads.isEmpty {
            CloudStatusIcon(label: "Waiting for \(digests.pendingDownloads.count) digest files in iCloud")
        } else if digests.deliveryFailed {
            CloudStatusIcon(label: "Digest delivery failed", failed: true)
        }
    }
}

struct SettingsToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Settings", systemImage: "gearshape")
                .labelStyle(.iconOnly)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(nil)
    }
}

struct CloudStatusIcon: View {
    let label: String
    var failed = false

    var body: some View {
        Image(systemName: failed ? "exclamationmark.icloud" : "icloud.and.arrow.down")
            .font(.title3)
            .foregroundStyle(.orange)
            .accessibilityLabel(label)
    }
}
