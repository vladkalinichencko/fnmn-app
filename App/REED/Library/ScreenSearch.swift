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
    var summary: String?
    var incomplete = false
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if searching {
                REEDStatusLine(text: "Searching…", isSpinning: true, tone: .active, lineLimit: 1)
                    .reedPageColumn(layout.pageWidth)
                    .padding(.top, REEDSpacing.sm)
                    .padding(.bottom, REEDSpacing.xs)
            } else if let summary, !empty {
                Text(summary)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(REEDColor.metaText)
                    .monospacedDigit()
                    .reedPageColumn(layout.pageWidth)
                    .padding(.top, REEDSpacing.sm)
                    .padding(.bottom, REEDSpacing.xs)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: REEDSpacing.section) {
                    content()
                    if incomplete, !searching, !empty {
                        Text("Some texts couldn’t be searched.")
                            .foregroundStyle(.secondary)
                    }
                }
                .reedPageColumn(layout.pageWidth)
                .padding(.vertical, REEDSpacing.gap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if empty {
                if searching {
                    EmptyView()
                } else if incomplete {
                    ContentUnavailableView("Search incomplete", systemImage: "exclamationmark.triangle")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}
