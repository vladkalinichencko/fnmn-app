import SwiftUI
import UniformTypeIdentifiers

struct LibraryFolderScreen: View {
    @Environment(ImportJobs.self) private var imports

    var body: some View {
        ContentUnavailableView {
            Label("Choose the REED folder", systemImage: "folder")
        } description: {
            Text("Feynman keeps its library in the REED folder in iCloud Drive. iOS lets the app in there once you point to it.")
        } actions: {
            if let folderJob = imports.jobs.first(where: \.readsLibraryFolder) {
                JobStatus(phase: folderJob.phase)
                    .frame(maxWidth: 280)
            }
            ChooseLibraryFolderButton(title: "Choose Folder")
                .buttonStyle(.glassProminent)
        }
    }
}

struct ChooseLibraryFolderButton: View {
    let title: LocalizedStringKey
    @Environment(ImportJobs.self) private var imports
    @State private var isPickingFolder = false

    var body: some View {
        Button(title, systemImage: "folder") {
            isPickingFolder = true
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { pickerResult in
            if case let .success(folderURL) = pickerResult {
                imports.send(.submit(.libraryFolder(folderURL), id: UUID()))
            }
        }
    }
}
