import REEDCore
import SwiftUI

struct DigestSearchResults: View {
    let query: String
    let onOpen: (DigestPackage.Post) -> Void
    @Environment(DigestModel.self) private var digests
    @Environment(\.openURL) private var openURL

    private var groups: [(digest: Digest, posts: [DigestPackage.Post])] {
        digests.digests.compactMap { digest in
            let matchingPosts = digest.package.posts(matching: query)
            return matchingPosts.isEmpty ? nil : (digest, matchingPosts)
        }
    }

    var body: some View {
        SearchResultsList(query: query, searching: false, empty: groups.isEmpty) {
            ForEach(groups, id: \.digest.id) { digestGroup in
                Section(Self.title(of: digestGroup.digest)) {
                    ForEach(digestGroup.posts) { digestPost in
                        row(digestPost)
                    }
                }
            }
        }
    }

    private func row(_ post: DigestPackage.Post) -> some View {
        Button {
            onOpen(post)
        } label: {
            if let matchedExcerpt = post.excerpt(matching: query) {
                ResultRow(
                    title: post.author.name,
                    subtitle: "@\(post.author.handle)",
                    excerpt: matchedExcerpt.text,
                    spans: [matchedExcerpt.span]
                )
            } else {
                ResultRow(title: post.author.name, subtitle: "@\(post.author.handle)")
            }
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .contextMenu {
            Button("Open the post in \(post.network.name)", systemImage: "safari") {
                openURL(post.permalink)
            }
        }
    }

    private static func title(of digest: Digest) -> String {
        let windowEnd = digest.package.window.to
        let dayPeriod = Calendar.current.component(.hour, from: windowEnd) < 16 ? "Morning" : "Evening"
        return "\(dayPeriod), \(windowEnd.formatted(.dateTime.month(.abbreviated).day()))"
    }
}
