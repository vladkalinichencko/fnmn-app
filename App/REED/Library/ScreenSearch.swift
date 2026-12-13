import REEDCore
import SwiftUI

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
                            .fill(Tokens.canvas)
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
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.sectionGap) {
                content()
                if searching, !empty {
                    ProgressView()
                        .progressViewStyle(GraySpinner())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, Tokens.gutter)
            .padding(.vertical, Tokens.gap)
        }
        .overlay {
            if empty {
                if searching {
                    ProgressView()
                        .progressViewStyle(GraySpinner())
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}
