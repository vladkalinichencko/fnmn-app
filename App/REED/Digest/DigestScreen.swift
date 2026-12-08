import REEDCore
import SwiftUI

struct DigestScreen: View {
    @Environment(DigestModel.self) private var digests
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @Environment(LibraryDialogs.self) private var dialogs
    @AppStorage(ReaderAppearance.columnKey) private var column = ReaderColumn.regular
    @State private var query = ""
    @State private var mediaPresenter = MediaPresenter()
    @Namespace private var mediaZoom

    var body: some View {
        @Bindable var navigation = navigation
        RouteStack(path: $navigation.digest) {
            content
                .searchResults(query: $query, active: digests.state == .ready) { searchQuery in
                    DigestSearchResults(query: searchQuery) { selectedPost in
                        navigation.digestPost = selectedPost.id
                        query = ""
                    }
                }
                .modifier(ReaderAppearanceModifier())
                .screenSearch($query)
                .navigationTitle("Digest")
                .appRefresh(title: "Digest")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            dialogs.send(.openSettings(.digest))
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                                .foregroundStyle(.primary)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ReaderAppearanceControls()
                        } label: {
                            Label("Display", systemImage: "textformat")
                                .foregroundStyle(.primary)
                        }
                    }
                }
        } destination: { route in
            switch route {
            case let .thread(postID):
                ThreadScreen(postID: postID)
                    .zoomDestination(of: postID)
                    .interactiveOnlyAtStackTop(route)
            }
        }
        .presentsMedia(mediaPresenter)
        .environment(\.mediaPresenter, mediaPresenter)
        .environment(\.mediaZoom, mediaZoom)
    }

    @ViewBuilder
    private var content: some View {
        switch digests.state {
        case .idle, .loading:
            Loading()
        case let .failed(errorMessage):
            ContentUnavailableView {
                Label("Digest unavailable", systemImage: "newspaper")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task {
                        await digests.sync(folder: library.cloudFolder)
                    }
                }
            }
        case .ready where digests.current == nil:
            ContentUnavailableView {
                Label("No digest yet", systemImage: "newspaper")
            } description: {
                Text(digests.lastError ?? "The Mac builds one twice a day and leaves it in the REED folder.")
            } actions: {
                Button("Refresh") {
                    Task {
                        await digests.sync(folder: library.cloudFolder)
                    }
                }
            }
        case .ready:
            magazine
        }
    }

    private var magazine: some View {
        @Bindable var digests = digests
        return ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(digests.digests) { digest in
                        let networkSections = digests.sections(of: digest)
                        VStack(spacing: 0) {
                            digestHeader(digest, networks: networkSections)
                            sections(of: digest, networks: networkSections)
                        }
                        .id(digest.id)
                    }
                }
            }
            .onAppear {
                revealPendingPost(using: scrollProxy)
            }
            .onChange(of: navigation.digestPost) { _, _ in
                revealPendingPost(using: scrollProxy)
            }
            .onChange(of: digests.digests.map(\.id)) { _, _ in
                revealPendingPost(using: scrollProxy)
            }
        }
    }

    private func revealPendingPost(using proxy: ScrollViewProxy) {
        guard let pendingPostID = navigation.digestPost else {
            return
        }
        guard let entry = digests.postEntry(pendingPostID) else {
            return
        }
        let targetDigest = entry.digest
        let targetPost = entry.post

        let foldsToExpand = [
            DigestFold.digest(targetDigest.id),
            .network(digest: targetDigest.id, network: targetPost.network)
        ] + targetPost.folders.map { topicFolder in
            .topic(digest: targetDigest.id, network: targetPost.network, folder: topicFolder)
        }
        for digestFold in foldsToExpand where digests.folded.contains(digestFold) {
            digests.toggleFold(digestFold)
        }

        navigation.digestPost = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            proxy.scrollTo(pendingPostID, anchor: .center)
        }
    }

    private func digestHeader(_ digest: Digest, networks: [DigestPackage.NetworkSection]) -> some View {
        let windowEnd = digest.package.window.to
        let dayPeriod = Calendar.current.component(.hour, from: windowEnd) < 16 ? "Morning" : "Evening"
        let digestFold: DigestFold = .digest(digest.id)
        let hiddenPostCount = networks.reduce(0) { runningTotal, networkSection in
            runningTotal + networkSection.topics.reduce(0) { topicTotal, topicSection in
                topicTotal + topicSection.posts.count
            }
        }

        return FoldableHeader(
            title: "\(dayPeriod), \(windowEnd.formatted(.dateTime.month(.abbreviated).day()))",
            font: .largeTitle.weight(.bold),
            fold: digestFold,
            hidden: hiddenPostCount,
            collapsed: digestFold.collapsed(in: digests.folded)
        )
        .padding(.horizontal, Tokens.gutter)
        .padding(.top, Tokens.sectionGap)
    }

    private func sections(of digest: Digest, networks: [DigestPackage.NetworkSection]) -> some View {
        let digestFold: DigestFold = .digest(digest.id)
        return LazyVStack(alignment: .leading, spacing: Tokens.sectionGap) {
            if !digestFold.collapsed(in: digests.folded) {
                ForEach(networks) { networkSection in
                    self.networkSection(of: networkSection, in: digest)
                }
            }
        }
        .padding(.horizontal, Tokens.gutter)
        .padding(.bottom, Tokens.sectionGap)
    }

    private func networkSection(of network: DigestPackage.NetworkSection, in digest: Digest) -> some View {
        let networkFold: DigestFold = .network(digest: digest.id, network: network.network)
        let isCollapsed = networkFold.collapsed(in: digests.folded)
        let hiddenPostCount = network.topics.reduce(0) { topicTotal, topicSection in
            topicTotal + topicSection.posts.count
        }

        return VStack(alignment: .leading, spacing: Tokens.gap) {
            FoldableHeader(
                title: network.network.name,
                font: .title2.weight(.bold),
                fold: networkFold,
                hidden: hiddenPostCount,
                collapsed: isCollapsed
            )
            if !isCollapsed {
                ForEach(network.topics) { topicSection in
                    self.topicSection(of: topicSection, network: network.network, in: digest)
                }
            }
        }
    }

    private func topicSection(
        of topic: DigestPackage.TopicSection,
        network: DigestPackage.Network,
        in digest: Digest
    ) -> some View {
        let topicFold: DigestFold = .topic(digest: digest.id, network: network, folder: topic.folder)
        let isCollapsed = topicFold.collapsed(in: digests.folded)

        return VStack(alignment: .leading, spacing: Tokens.gap) {
            FoldableHeader(
                title: topic.folder.uppercased(),
                font: .caption.weight(.semibold),
                secondary: true,
                fold: topicFold,
                hidden: topic.posts.count,
                collapsed: isCollapsed
            )
            if !isCollapsed {
                CardColumns(
                    items: topic.posts,
                    idealWidth: column.cardWidth,
                    height: PostCard.estimatedHeight,
                    separates: true
                ) { digestPost in
                    PostCard(post: digestPost, digest: digest, opensThread: digestPost.hasThread)
                        .id(digestPost.id)
                }
            }
        }
    }
}

private struct FoldableHeader: View {
    let title: String
    var font: Font = .body
    var secondary = false
    let fold: DigestFold
    let hidden: Int
    let collapsed: Bool
    @Environment(DigestModel.self) private var digests

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.gap) {
            Text(title)
                .font(font)
            Spacer(minLength: Tokens.gap)
            if collapsed, hidden > 0 {
                Text(hidden, format: .number)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            }
            if hidden > 0 {
                DisclosureChevron(open: !collapsed, width: 18)
            }
        }
        .foregroundStyle(secondary ? .secondary : .primary)
        .animation(.snappy(duration: 0.22), value: collapsed)
        .contentShape(.rect)
        .onTapGesture {
            digests.toggleFold(fold)
        }
    }
}

private extension ReaderColumn {
    var cardWidth: CGFloat {
        switch self {
        case .narrow:
            280
        case .regular:
            330
        case .wide:
            420
        }
    }
}
