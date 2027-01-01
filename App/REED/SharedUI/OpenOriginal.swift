import SwiftUI

struct OpenOriginalButton: View {
    let itemID: String
    let page: URL?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        switch library.original(of: itemID, page: page) {
        case let .web(originalWebURL)?:
            Link(destination: originalWebURL) {
                Label("Open Original", systemImage: "arrow.up.right")
            }
        case let .file(originalFileURL)?:
            Button("Open Original", systemImage: "doc") {
                Task {
                    await library.preview(originalFileURL)
                }
            }
        case nil:
            EmptyView()
        }
    }
}
