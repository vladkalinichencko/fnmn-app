import REEDCore
import SwiftUI
import Textual

extension DigestPackage.Post {
    var hasThread: Bool {
        context != nil || !comments.isEmpty
    }
}

struct PostCard: View {
    let post: DigestPackage.Post
    let digest: Digest
    var opensThread = false
    var showsContext = true
    @Environment(WindowNavigation.self) private var navigation
    @Environment(DigestModel.self) private var digests
    @Environment(ImportJobs.self) private var imports
    @Environment(\.openURL) private var openURL

    var body: some View {
        if opensThread {
            card.zoomSource(of: post.id)
        } else {
            card
        }
    }

    private var card: some View {
        cardContent
            .background {
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .onTapGesture {
                        openThread()
                    }
                    .contextMenu {
                        menu
                    } preview: {
                        cardPeek
                    }
            }
            .accessibilityAction(named: "Open the thread") {
                openThread()
            }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if opensThread {
                    Rectangle()
                        .fill(.secondary.opacity(0.4))
                        .frame(width: 3)
                        .frame(maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 10) {
                    header
                    if let text = post.text {
                        PostText(text: text)
                    }
                    attachments
                    if (post.mediaErrors ?? 0) > 0, post.attachments.isEmpty {
                        mediaPlaceholder
                    }
                    if showsContext, let context = post.context {
                        contextBlock(context)
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cardPeek: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(post.author.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(post.network.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            if let text = post.text {
                Text(Self.peekText(text))
                    .font(.callout)
                    .lineLimit(10)
            }
            if let thumbnailMedia = peekThumbnail {
                FileImage(url: digest.url(of: thumbnailMedia.path), contentMode: .fill)
                    .frame(height: 160)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
            }
        }
        .padding(Tokens.tilePadding)
        .frame(width: 300, alignment: .topLeading)
        .plate(cornerRadius: Tokens.plateRadius)
    }

    private var peekThumbnail: DigestPackage.Post.Media? {
        for attachment in post.attachments {
            switch attachment {
            case .image(let imageMedia):
                return imageMedia
            case .video(let videoAttachment):
                if let posterMedia = videoAttachment.poster {
                    return posterMedia
                }
            case .card(let linkCard):
                if let cardImage = linkCard.image {
                    return cardImage
                }
            }
        }
        return nil
    }

    static func peekText(_ markdown: String) -> AttributedString {
        let markdownOptions = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        var attributedText = (try? AttributedString(markdown: markdown, options: markdownOptions))
            ?? AttributedString(markdown)
        for linkRange in attributedText.runs.filter({ $0.link != nil }).map(\.range) {
            attributedText[linkRange].link = nil
        }
        return attributedText
    }

    private func openThread() {
        guard opensThread else {
            return
        }
        navigation.open(.thread(post.id))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(post.author.name)
                .font(.body.weight(.semibold))
                .lineLimit(1)
            PostOpenButton(
                url: post.permalink,
                label: "Open the post in \(post.network.name)",
                font: .callout
            )
            Spacer(minLength: 8)
        }
    }

    private var attachmentRuns: [[DigestPackage.Post.Attachment]] {
        var groupedRuns: [[DigestPackage.Post.Attachment]] = []
        for attachment in post.attachments {
            if attachment.image != nil, groupedRuns.last?.first?.image != nil {
                groupedRuns[groupedRuns.count - 1].append(attachment)
            } else {
                groupedRuns.append([attachment])
            }
        }
        return groupedRuns
    }

    @ViewBuilder
    private var attachments: some View {
        ForEach(Array(attachmentRuns.enumerated()), id: \.offset) { _, attachmentRun in
            if attachmentRun.count == 1, let singleAttachment = attachmentRun.first {
                attachment(singleAttachment, square: false)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 2),
                        GridItem(.flexible(), spacing: 2)
                    ],
                    spacing: 2
                ) {
                    ForEach(Array(attachmentRun.enumerated()), id: \.offset) { _, gridAttachment in
                        attachment(gridAttachment, square: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func attachment(_ attachment: DigestPackage.Post.Attachment, square: Bool) -> some View {
        switch attachment {
        case .image(let imageMedia):
            picture(imageMedia, square: square)
        case .video(let videoAttachment):
            poster(videoAttachment)
        case .card(let linkCard):
            cardPreview(linkCard)
        }
    }

    private var mediaPlaceholder: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark")
                .foregroundStyle(.secondary)
            Text("Picture unavailable")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
        }
        .padding(.vertical, 4)
    }

    private func picture(_ imageMedia: DigestPackage.Post.Media, square: Bool) -> some View {
        let aspectRatio = square ? 1 : CGFloat(imageMedia.width) / CGFloat(max(imageMedia.height, 1))
        return FileImage(url: digest.url(of: imageMedia.path), contentMode: .fill)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
            .opensMedia(digest.url(of: imageMedia.path))
    }

    @ViewBuilder
    private func poster(_ video: DigestPackage.Post.Video) -> some View {
        let aspectRatio = CGFloat(video.poster?.width ?? 16) / CGFloat(max(video.poster?.height ?? 9, 1))
        if let videoFile = video.file {
            let videoPosterView = ZStack {
                if let posterMedia = video.poster {
                    FileImage(url: digest.url(of: posterMedia.path), contentMode: .fill)
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(.black.opacity(0.35), in: Circle())
                }
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))

            videoPosterView.opensMedia(digest.url(of: videoFile.path))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: mediaRadius, style: .continuous)
                    .fill(Tokens.plateTint)
                Image(systemName: "play.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
        }
    }

    @ViewBuilder
    private func cardPreview(_ card: DigestPackage.Post.Card) -> some View {
        let linkPreviewTile = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption2)
                Text(card.domain ?? card.url?.host() ?? "Link")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let cardURL = card.url {
                    PostOpenButton(url: cardURL, label: "Open the link")
                }
            }
            .foregroundStyle(.secondary)

            if let cardTitle = card.title {
                Text(cardTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(3)
            }
            if let cardDescription = card.description {
                Text(cardDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            if let cardImage = card.image {
                FileImage(url: digest.url(of: cardImage.path), contentMode: .fill)
                    .aspectRatio(CGFloat(cardImage.width) / CGFloat(max(cardImage.height, 1)), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: mediaRadius, style: .continuous))

        if let cardURL = card.url {
            linkPreviewTile
                .contentShape(.rect)
                .onTapGesture {
                    openURL(cardURL)
                }
                .accessibilityLabel("Open the link")
        } else {
            linkPreviewTile
        }
    }

    @ViewBuilder
    private func contextBlock(_ context: DigestPackage.Post.Context) -> some View {
        if let parentPost = context.post {
            ContextPostBlock(kind: context.kind, post: parentPost, lines: 3)
        } else {
            HStack(alignment: .top, spacing: 10) {
                Rectangle()
                    .fill(.secondary.opacity(0.4))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
                PostContextLabel(kind: context.kind, text: Self.contextLabel(context))
            }
            .padding(.leading, 8)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Save to Library", systemImage: "books.vertical") {
            imports.send(.submit(.link(post.permalink), id: UUID()))
        }
        Button("Open in \(post.network.name)", systemImage: "arrow.up.right.square") {
            openURL(post.permalink)
        }
    }

    private var mediaRadius: CGFloat {
        Tokens.concentric(Tokens.plateRadius, inset: Tokens.tilePadding)
    }

    static func estimatedHeight(_ post: DigestPackage.Post, width: CGFloat) -> Double {
        var estimatedTotalHeight = 120.0
        if let postBody = post.text, !postBody.isEmpty {
            estimatedTotalHeight += (Double(postBody.count) / max(width / 8.5, 20)).rounded(.up) * 21
        }

        var attachmentIndex = 0
        while attachmentIndex < post.attachments.count {
            switch post.attachments[attachmentIndex] {
            case .image:
                var imageRunEnd = attachmentIndex
                while imageRunEnd < post.attachments.count, post.attachments[imageRunEnd].image != nil {
                    imageRunEnd += 1
                }
                let consecutiveImageCount = imageRunEnd - attachmentIndex
                if consecutiveImageCount == 1, let singleImage = post.attachments[attachmentIndex].image {
                    estimatedTotalHeight += width * Double(singleImage.height) / Double(max(singleImage.width, 1))
                } else {
                    estimatedTotalHeight += Double((consecutiveImageCount + 1) / 2) * width / 2
                }
                attachmentIndex = imageRunEnd
            case .video(let videoAttachment):
                if let posterMedia = videoAttachment.poster {
                    estimatedTotalHeight += width * Double(posterMedia.height) / Double(max(posterMedia.width, 1))
                }
                attachmentIndex += 1
            case .card(let linkCard):
                estimatedTotalHeight += 120
                if let cardImage = linkCard.image {
                    estimatedTotalHeight += width * Double(cardImage.height) / Double(max(cardImage.width, 1)) * 0.5
                }
                attachmentIndex += 1
            }
        }

        if post.context != nil {
            estimatedTotalHeight += 40
        }
        if (post.mediaErrors ?? 0) > 0, post.attachments.isEmpty {
            estimatedTotalHeight += 30
        }

        return estimatedTotalHeight
    }

    static func icon(_ kind: DigestPackage.Post.Context.Kind) -> String {
        switch kind {
        case .reply:
            "arrowshape.turn.up.left"
        case .repost:
            "arrow.2.squarepath"
        case .quote:
            "quote.opening"
        }
    }

    static func contextLabel(_ context: DigestPackage.Post.Context) -> String {
        let authorName = context.post.map { contextPost in
            contextPost.author.name
        } ?? "a post that is gone"
        return "\(context.kind.action) \(authorName)"
    }
}

struct ContextPostBlock: View {
    let kind: DigestPackage.Post.Context.Kind
    let post: DigestPackage.Post.ContextPost
    var lines: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(.secondary.opacity(0.4))
                .frame(width: 2)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PostContextLabel(kind: kind, text: "\(kind.action) \(post.author.name)")
                    Spacer(minLength: 8)
                    PostOpenButton(url: post.permalink, label: "Open the post in \(post.network.name)")
                }
                if let postBody = post.text {
                    textView(postBody)
                }
            }
        }
        .padding(.leading, 8)
        .modifier(ContextTap(postID: post.id))
    }

    @ViewBuilder
    private func textView(_ text: String) -> some View {
        if let lines {
            Text(PostCard.peekText(text))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(lines)
        } else {
            PostText(text: text)
        }
    }
}

private struct ContextTap: ViewModifier {
    let postID: String
    @Environment(WindowNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .onTapGesture {
                open()
            }
    }

    private func open() {
        navigation.open(.thread(postID))
    }
}
