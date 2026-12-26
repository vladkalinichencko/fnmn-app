import SwiftUI
import UniformTypeIdentifiers
import REEDDesignSystem

struct LibraryFolderScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports

    var body: some View {
        if library.requiresUserFolderSelection {
            ContentUnavailableView {
                Label("Choose the REED folder", systemImage: "folder")
            } description: {
                Text("REED keeps its library in the REED folder in iCloud Drive. iOS lets the app in there once you point to it.")
            } actions: {
                if let folderJob = imports.jobs.first(where: \.readsLibraryFolder) {
                    JobStatus(phase: folderJob.phase)
                        .frame(maxWidth: 280)
                }
                ChooseLibraryFolderButton(title: "Choose Folder")
                    .reedSystemButton(prominent: true)
            }
        } else {
            REEDLoadingView()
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
        .disabled(imports.jobs.contains(where: \.isPreparing))
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { pickerResult in
            if case let .success(folderURL) = pickerResult {
                imports.send(.submit(.libraryFolder(folderURL), id: UUID()))
            }
        }
    }
}
