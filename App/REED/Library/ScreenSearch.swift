import REEDCore
import SwiftUI
import REEDDesignSystem

extension View {
    func screenSearch(_ query: Binding<String>) -> some View {
        searchable(text: query, placement: .navigationBarDrawer(displayMode: .automatic))
    }

    func debouncedSearch(_ query: String, into debouncedQuery: Binding<String>) -> some View {
        task(id: query) {
            if query.isEmpty {
                debouncedQuery.wrappedValue = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else {
                return
            }
            debouncedQuery.wrappedValue = query
        }
    }

    func noResults(for query: String, when empty: Bool) -> some View {
        overlay {
            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty, empty {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        }
    }

    func searchResults<Results: View>(
        query: Binding<String>,
        active: Bool = true,
        @ViewBuilder results: @escaping (String) -> Results
    ) -> some View {
        modifier(SearchResultsOverlay(query: query, active: active, results: results))
    }
}

private struct SearchResultsOverlay<Results: View>: ViewModifier {
    @Binding var query: String
    let active: Bool
    let results: (String) -> Results

    func body(content: Content) -> some View {
        ZStack {
            content
            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if active, !trimmedQuery.isEmpty {
                results(query)
                    .background {
                        Rectangle()
                            .fill(REEDColor.canvas)
                            .ignoresSafeArea()
                    }
            }
        }
    }
}

struct SearchResultsList<Content: View>: View {
    let query: String
    let searching: Bool
    let empty: Bool
    var incomplete = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: REEDSpacing.section) {
                content()
                if incomplete, !searching, !empty {
                    Text("Some texts couldn’t be searched.")
                        .foregroundStyle(.secondary)
                }
                if searching, !empty {
                    ProgressView()
                        .progressViewStyle(REEDGraySpinner())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, REEDSpacing.gutter)
            .padding(.vertical, REEDSpacing.gap)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if empty {
                if searching {
                    ProgressView()
                        .progressViewStyle(REEDGraySpinner())
                } else if incomplete {
                    ContentUnavailableView("Search incomplete", systemImage: "exclamationmark.triangle")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}
