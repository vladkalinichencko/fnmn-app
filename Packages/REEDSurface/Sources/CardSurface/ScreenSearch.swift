import REEDDesignSystem
import SwiftUI

public extension View {
    func screenSearch(_ query: Binding<String>) -> some View {
        #if os(iOS)
        searchable(text: query, placement: .navigationBarDrawer(displayMode: .automatic))
        #else
        searchable(text: query, placement: .automatic)
        #endif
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
                REEDStateMessage(
                    "No Results for “\(trimmedQuery)”",
                    systemImage: "magnifyingglass",
                    message: "Check the spelling or try a new search."
                )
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
                        ZStack {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                            Rectangle()
                                .fill(REEDColor.canvas.opacity(0.45))
                        }
                        .ignoresSafeArea()
                    }
            }
        }
    }
}

public struct SearchResultsList<Content: View, HeaderAccessory: View>: View {
    public let query: String
    public let searching: Bool
    public let empty: Bool
    public var summary: String?
    public var incomplete: Bool
    @AppStorage(ItemLayout.storageKey) private var layout = ItemLayout.grid
    @ViewBuilder public let headerAccessory: () -> HeaderAccessory
    @ViewBuilder public let content: () -> Content

    public init(
        query: String,
        searching: Bool,
        empty: Bool,
        summary: String? = nil,
        incomplete: Bool = false,
        @ViewBuilder headerAccessory: @escaping () -> HeaderAccessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.query = query
        self.searching = searching
        self.empty = empty
        self.summary = summary
        self.incomplete = incomplete
        self.headerAccessory = headerAccessory
        self.content = content
    }

    public var body: some View {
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
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top, spacing: 0) {
            if searching || (summary != nil && !empty) {
                HStack(alignment: .center, spacing: REEDSpacing.sm) {
                    if searching {
                        REEDStatusLine(text: "Searching…", isSpinning: true, tone: .active, lineLimit: 1)
                    } else if let summary, !empty {
                        Text(summary)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(REEDColor.metaText)
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .reedPageColumn(layout.pageWidth)
                .padding(.top, REEDSpacing.sm)
                .padding(.bottom, REEDSpacing.xs)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !empty {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    headerAccessory()
                }
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.bottom, REEDSpacing.sm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if empty {
                if searching {
                    EmptyView()
                } else if incomplete {
                    REEDStateMessage("Search incomplete", systemImage: "exclamationmark.triangle")
                } else {
                    REEDStateMessage(
                        "No Results for “\(query)”",
                        systemImage: "magnifyingglass",
                        message: "Check the spelling or try a new search."
                    )
                }
            }
        }
    }
}

public extension SearchResultsList where HeaderAccessory == EmptyView {
    init(
        query: String,
        searching: Bool,
        empty: Bool,
        summary: String? = nil,
        incomplete: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            query: query,
            searching: searching,
            empty: empty,
            summary: summary,
            incomplete: incomplete,
            headerAccessory: {
                EmptyView()
            },
            content: content
        )
    }
}
