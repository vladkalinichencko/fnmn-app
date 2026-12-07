import REEDCore
import SwiftUI
import Textual

struct ThreadScreen: View {
    let postID: String
    @Environment(DigestModel.self) private var digests

    var body: some View {
        ScrollView {
            if let digest = digests.digest(of: postID),
               let focalPost = digest.package.posts.first(where: { $0.id == postID }) {
                let authorComments = focalPost.comments.filter { comment in
                    isAuthor(comment, of: focalPost)
                }
                let replyComments = focalPost.comments.filter { comment in
                    !isAuthor(comment, of: focalPost)
                }

                VStack(alignment: .leading, spacing: Tokens.gap) {
                    PostCard(post: focalPost, digest: digest, showsContext: false)
                    if let postContext = focalPost.context, let parentPost = postContext.post {
                        ContextPostBlock(kind: postContext.kind, post: parentPost)
                    }
                    ForEach(Array(authorComments.enumerated()), id: \.offset) { _, authorComment in
                        commentCard(authorComment)
                    }
                    if !replyComments.isEmpty {
                        Text("Replies")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(Array(replyComments.enumerated()), id: \.offset) { _, replyComment in
                            commentCard(replyComment)
                        }
                    }
                }
                .padding(.horizontal, Tokens.gutter)
                .padding(.top, Tokens.gap)
                .padding(.bottom, Tokens.sectionGap)
            } else if let contextPost = digests.contextPost(postID) {
                contextPostCard(contextPost)
                    .padding(.horizontal, Tokens.gutter)
                    .padding(.top, Tokens.gap)
                    .padding(.bottom, Tokens.sectionGap)
            } else {
                ContentUnavailableView("The post is gone", systemImage: "text.bubble")
            }
        }
        .modifier(ReaderAppearanceModifier())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        digests.post(postID)?.author.name
            ?? digests.contextPost(postID)?.author.name
            ?? "Thread"
    }

    private func isAuthor(_ comment: DigestPackage.Post.Comment, of post: DigestPackage.Post) -> Bool {
        if let commentHandle = comment.handle {
            return commentHandle.caseInsensitiveCompare(post.author.handle) == .orderedSame
        }
        return comment.author == post.author.name
    }

    private func contextPostCard(_ post: DigestPackage.Post.ContextPost) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(post.author.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(post.network.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                PostOpenButton(
                    url: post.permalink,
                    label: "Open the post in \(post.network.name)"
                )
                Spacer(minLength: 8)
            }
            if let postBody = post.text {
                PostText(text: postBody)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commentCard(_ comment: DigestPackage.Post.Comment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(comment.author)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                if let replyPermalink = comment.permalink {
                    PostOpenButton(url: replyPermalink, label: "Open the reply")
                }
                Spacer(minLength: 8)
            }
            PostText(text: comment.text)
        }
        .padding(.vertical, 8)
    }
}
