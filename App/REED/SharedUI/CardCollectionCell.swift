import CorePrimitives
import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

enum CollectionMembership: Equatable {
    case none
    case partial
    case all

    static func state(
        of itemIDs: [String],
        in collectionName: String,
        albumsOf: (String) -> [String]
    ) -> CollectionMembership {
        guard !itemIDs.isEmpty else {
            return .none
        }
        let matchingCount = itemIDs.filter { itemID in
            albumsOf(itemID).contains(collectionName)
        }.count
        if matchingCount == 0 {
            return .none
        }
        if matchingCount == itemIDs.count {
            return .all
        }
        return .partial
    }
}

enum GridCardKind: Hashable {
    case item(
        LibraryItem,
        album: String?,
        dimmed: Bool,
        progress: Double?,
        showsEmptyProgress: Bool,
        isSelecting: Bool,
        isSelected: Bool
    )
    case collection(
        AlbumSummary,
        membership: CollectionMembership?
    )
}

struct GridCard: Hashable, Identifiable {
    let id: String
    let kind: GridCardKind

    var cover: Cover? {
        switch kind {
        case let .item(item, _, _, _, _, _, _):
            item.cover
        case let .collection(album, _):
            album.front.first?.cover
        }
    }
}

final class CardCollectionCell: UICollectionViewCell {
    static let reuseIdentifier = "CardCollectionCell"

    private let backSheetTwo = CALayer()
    private let backSheetOne = CALayer()
    private let frontContainer = UIView()
    private let coverImageView = UIImageView()
    private let excerptLabel = UILabel()
    private let fadeLayer = CAGradientLayer()
    private let vignetteLayer = CALayer()
    private let captionGlassView: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        let view = UIVisualEffectView(effect: effect)
        view.clipsToBounds = true
        return view
    }()
    private let metaLabel = UILabel()
    private let titleLabel = UILabel()
    private let progressTrack = CALayer()
    private let progressFill = CALayer()
    private let badgeContainer: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        view.clipsToBounds = true
        return view
    }()
    private let badgeImageView = UIImageView()
    private let emptyCollectionIconView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .largeTitle)
        let imageView = UIImageView(image: UIImage(systemName: "rectangle.stack", withConfiguration: config))
        imageView.contentMode = .scaleAspectFit
        imageView.isHidden = true
        return imageView
    }()

    private var isCollectionCard = false
    private var isEmptyCollection = false
    private var showsFade = false
    private var showsVignette = false
    private var hasProgressLine = false
    private var progressFraction = 0.0
    private let coverRunner = CardCellCoverRunner()

    private static let fadeLocations: [NSNumber] = (0 ... 12).map { step in
        NSNumber(value: Double(step) / 12)
    }

    private static func makeFadeColors(using traitCollection: UITraitCollection) -> [CGColor] {
        let resolvedPlateTint = UIColor(REEDColor.plateTint).resolvedColor(with: traitCollection)
        return (0 ... 12).map { step in
            let normalized = Double(step) / 12
            let smooth = normalized * normalized * (3 - 2 * normalized)
            return resolvedPlateTint.withAlphaComponent(smooth).cgColor
        }
    }

    private static let titleFont: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .title3)
        let descriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor
        let bold = UIFont(descriptor: descriptor, size: base.pointSize)
        return UIFont.systemFont(ofSize: bold.pointSize, weight: .black)
    }()

    private static let metaFont: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .subheadline)
        return UIFont.monospacedDigitSystemFont(ofSize: base.pointSize, weight: .semibold)
    }()

    private static let excerptFont: UIFont = UIFont.preferredFont(forTextStyle: .callout)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        backSheetTwo.cornerRadius = REEDRadius.tile
        backSheetTwo.cornerCurve = .continuous
        backSheetTwo.borderWidth = 0.5
        contentView.layer.addSublayer(backSheetTwo)

        backSheetOne.cornerRadius = REEDRadius.tile
        backSheetOne.cornerCurve = .continuous
        backSheetOne.borderWidth = 0.5
        contentView.layer.addSublayer(backSheetOne)

        frontContainer.layer.cornerRadius = REEDRadius.tile
        frontContainer.layer.cornerCurve = .continuous
        frontContainer.layer.borderWidth = 0.5
        frontContainer.clipsToBounds = true
        contentView.addSubview(frontContainer)

        excerptLabel.numberOfLines = 10
        excerptLabel.lineBreakMode = .byTruncatingTail
        excerptLabel.font = Self.excerptFont
        excerptLabel.adjustsFontForContentSizeCategory = true
        excerptLabel.textAlignment = .left
        frontContainer.addSubview(excerptLabel)

        frontContainer.addSubview(emptyCollectionIconView)

        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        frontContainer.addSubview(coverImageView)

        fadeLayer.startPoint = CGPoint(x: 0.5, y: 0.35)
        fadeLayer.endPoint = CGPoint(x: 0.5, y: 1)
        fadeLayer.locations = Self.fadeLocations
        frontContainer.layer.addSublayer(fadeLayer)

        frontContainer.layer.addSublayer(vignetteLayer)

        captionGlassView.cornerConfiguration = .corners(radius: .fixed(REEDRadius.caption))
        contentView.addSubview(captionGlassView)

        metaLabel.font = Self.metaFont
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.numberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail
        captionGlassView.contentView.addSubview(metaLabel)

        titleLabel.font = Self.titleFont
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        captionGlassView.contentView.addSubview(titleLabel)

        progressTrack.cornerCurve = .continuous
        progressFill.cornerCurve = .continuous
        captionGlassView.contentView.layer.addSublayer(progressTrack)
        captionGlassView.contentView.layer.addSublayer(progressFill)

        badgeImageView.contentMode = .scaleAspectFit
        badgeContainer.contentView.addSubview(badgeImageView)
        contentView.addSubview(badgeContainer)

        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverRunner.cancel()
        coverImageView.image = nil
        coverImageView.isHidden = true
        excerptLabel.text = nil
        emptyCollectionIconView.isHidden = true
        badgeContainer.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutCardGeometry()
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let colorChanged = previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true
        let scaleChanged = previousTraitCollection?.displayScale != traitCollection.displayScale
        if colorChanged || scaleChanged {
            applyColors()
        }
    }

    func configure(
        card: GridCard,
        library: LibraryModel,
        displayScale: CGFloat
    ) {
        coverRunner.cancel()

        let cover: Cover?
        switch card.kind {
        case let .item(item, _, dimmed, progress, showsEmptyProgress, isSelecting, isSelected):
            isCollectionCard = false
            isEmptyCollection = false
            emptyCollectionIconView.isHidden = true
            showsFade = true
            showsVignette = item.cover != nil
            hasProgressLine = showsEmptyProgress || (progress ?? 0) > 0
            progressFraction = min(max(progress ?? 0, 0), 1)
            cover = item.cover

            frontContainer.transform = .identity
            backSheetOne.isHidden = true
            backSheetTwo.isHidden = true
            fadeLayer.isHidden = false
            vignetteLayer.isHidden = !showsVignette
            progressTrack.isHidden = !hasProgressLine
            progressFill.isHidden = !(hasProgressLine && progressFraction > 0)

            let metaText = item.source?.name
                ?? item.addedAt?.formatted(date: .numeric, time: .omitted)
                ?? ""
            metaLabel.text = metaText
            metaLabel.isHidden = metaText.isEmpty
            titleLabel.text = String(item.title.prefix(240))
            titleLabel.numberOfLines = 3
            titleLabel.textColor = dimmed ? UIColor(REEDColor.metaText) : .label
            let rawExcerpt = item.excerpt ?? item.source?.name ?? ""
            excerptLabel.text = String(rawExcerpt.prefix(400))
            excerptLabel.alpha = dimmed ? 0.78 : 1
            coverImageView.alpha = dimmed ? 0.78 : 1

            if isSelecting {
                configureBadge(
                    symbol: isSelected ? "checkmark.circle.fill" : "circle",
                    tinted: isSelected,
                    secondary: !isSelected
                )
            } else {
                configureBadge(symbol: nil, tinted: false)
            }

        case let .collection(album, membership):
            isCollectionCard = true
            showsFade = false
            let frontItem = album.front.first
            isEmptyCollection = frontItem == nil
            cover = frontItem?.cover
            showsVignette = cover != nil
            hasProgressLine = false
            progressFraction = 0

            backSheetOne.isHidden = isEmptyCollection
            backSheetTwo.isHidden = isEmptyCollection
            fadeLayer.isHidden = true
            vignetteLayer.isHidden = !showsVignette
            progressTrack.isHidden = true
            progressFill.isHidden = true

            metaLabel.text = album.count.formatted(.number)
            metaLabel.isHidden = false
            titleLabel.text = album.name
            titleLabel.numberOfLines = 2
            titleLabel.textColor = .label
            if let frontItem {
                emptyCollectionIconView.isHidden = true
                let rawTitle = frontItem.title
                excerptLabel.text = String(rawTitle.prefix(240))
            } else {
                emptyCollectionIconView.isHidden = false
                excerptLabel.text = nil
            }
            excerptLabel.alpha = 1
            coverImageView.alpha = 1

            switch membership {
            case .all?:
                configureBadge(symbol: "checkmark.circle.fill", tinted: true)
            case .partial?:
                configureBadge(symbol: "minus.circle.fill", tinted: true)
            case .none?, nil:
                configureBadge(symbol: nil, tinted: false)
            }
        }

        if let cover {
            let coverURL = resolvedURL(for: cover, library: library)
            let pixels = ImageFiles.cardThumbnailPixels(displayScale: displayScale)
            if let asset = ImageFiles.cachedAsset(at: coverURL, covering: pixels) {
                applyAsset(asset)
            } else {
                applyMissingCover()
                coverRunner.load(url: coverURL, pixels: pixels) { [weak self] loaded in
                    self?.applyAsset(loaded)
                }
            }
        } else {
            applyMissingCover()
        }

        setNeedsLayout()
    }

    private func applyMissingCover() {
        coverImageView.image = nil
        coverImageView.isHidden = true
        excerptLabel.isHidden = isEmptyCollection
    }

    private func applyAsset(_ asset: ImageFiles.CachedAsset) {
        coverImageView.image = asset.image
        coverImageView.isHidden = false
        excerptLabel.isHidden = true
    }

    private func configureBadge(symbol: String?, tinted: Bool, secondary: Bool = false) {
        guard let symbol else {
            badgeContainer.isHidden = true
            return
        }
        let config = UIImage.SymbolConfiguration(textStyle: .title3, scale: .medium)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))
        badgeImageView.image = UIImage(systemName: symbol, withConfiguration: config)
        if tinted {
            badgeImageView.tintColor = UIColor(REEDColor.accent)
        } else if secondary {
            badgeImageView.tintColor = .secondaryLabel
        } else {
            badgeImageView.tintColor = .label
        }
        badgeContainer.isHidden = false
    }

    private func resolvedURL(for cover: Cover, library: LibraryModel) -> URL {
        switch cover {
        case let .articleFile(materialID, _), let .stored(materialID):
            library.coverFile(materialID)
        case let .remote(remoteURL):
            remoteURL
        }
    }

    private func layoutCardGeometry() {
        let bounds = contentView.bounds
        let frontFrame: CGRect
        if isCollectionCard {
            let maxWidth = REEDCollectionStack<EmptyView>.maxCardWidth(
                fitting: bounds.width,
                aspectRatio: REEDMetrics.cardAspect
            )
            let cardSize = REEDCollectionStack<EmptyView>.cardSize(
                forWidth: maxWidth,
                aspectRatio: REEDMetrics.cardAspect
            )
            let transforms = REEDCollectionStack<EmptyView>.fanTransforms
            let activeTransform = isEmptyCollection
                ? REEDFanCardTransform(degrees: -3, offset: .zero)
                : transforms[0]
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            frontFrame = CGRect(
                x: center.x - cardSize.width / 2 + activeTransform.offset.width,
                y: center.y - cardSize.height / 2 + activeTransform.offset.height,
                width: cardSize.width,
                height: cardSize.height
            )
            frontContainer.transform = .identity
            frontContainer.frame = frontFrame
            frontContainer.transform = CGAffineTransform(rotationAngle: activeTransform.degrees * .pi / 180)

            backSheetTwo.setAffineTransform(.identity)
            backSheetTwo.bounds = CGRect(origin: .zero, size: cardSize)
            backSheetTwo.position = CGPoint(
                x: center.x + transforms[2].offset.width,
                y: center.y + transforms[2].offset.height
            )
            backSheetTwo.setAffineTransform(CGAffineTransform(rotationAngle: transforms[2].degrees * .pi / 180))

            backSheetOne.setAffineTransform(.identity)
            backSheetOne.bounds = CGRect(origin: .zero, size: cardSize)
            backSheetOne.position = CGPoint(
                x: center.x + transforms[1].offset.width,
                y: center.y + transforms[1].offset.height
            )
            backSheetOne.setAffineTransform(CGAffineTransform(rotationAngle: transforms[1].degrees * .pi / 180))
        } else {
            frontFrame = bounds
            frontContainer.transform = .identity
            frontContainer.frame = frontFrame
        }

        let innerBounds = frontContainer.bounds
        coverImageView.frame = innerBounds
        let excerptPadding = REEDMetrics.cardPadding
        excerptLabel.frame = innerBounds.insetBy(dx: excerptPadding, dy: excerptPadding)
        emptyCollectionIconView.frame = innerBounds
        fadeLayer.frame = innerBounds
        vignetteLayer.frame = innerBounds

        let captionWidth = REEDMetrics.captionWidth(in: bounds.width)
        let inset = REEDMetrics.captionInset
        let pillWidth = max(captionWidth - inset * 2, 0)
        let horizontalPadding = REEDMetrics.cardPadding - 2
        let textWidth = max(pillWidth - horizontalPadding * 2, 0)
        let metaHeight: CGFloat = metaLabel.isHidden
            ? 0
            : metaLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        let titleHeight = titleLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        let spacing: CGFloat = metaHeight > 0 ? REEDSpacing.xs : 0
        let bottomExtra = hasProgressLine ? REEDMetrics.progressClearance - horizontalPadding : 0
        let pillHeight = horizontalPadding + metaHeight + spacing + titleHeight + horizontalPadding + bottomExtra
        let pillX = bounds.midX - pillWidth / 2
        let pillY = bounds.maxY - inset - pillHeight

        captionGlassView.frame = CGRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
        let captionBounds = captionGlassView.contentView.bounds

        var cursorY = horizontalPadding
        if metaHeight > 0 {
            metaLabel.frame = CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: metaHeight)
            cursorY += metaHeight + spacing
        }
        titleLabel.frame = CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: titleHeight)

        if hasProgressLine {
            let lineWidth = max(captionBounds.width - REEDRadius.caption * 2, 0)
            let lineY = captionBounds.height - REEDMetrics.progressInset - REEDMetrics.progressThickness
            progressTrack.frame = CGRect(
                x: REEDRadius.caption,
                y: lineY,
                width: lineWidth,
                height: REEDMetrics.progressThickness
            )
            progressTrack.cornerRadius = REEDMetrics.progressThickness / 2
            let fillWidth = min(max(lineWidth * progressFraction, REEDMetrics.progressThickness), lineWidth)
            progressFill.frame = CGRect(
                x: REEDRadius.caption,
                y: lineY,
                width: fillWidth,
                height: REEDMetrics.progressThickness
            )
            progressFill.cornerRadius = REEDMetrics.progressThickness / 2
        }

        let iconSize = badgeImageView.intrinsicContentSize
        let badgeDiameter = max(ceil(max(iconSize.width, iconSize.height)) + 14, 34)
        badgeContainer.frame = CGRect(
            x: bounds.maxX - badgeDiameter - 6,
            y: bounds.minY + 6,
            width: badgeDiameter,
            height: badgeDiameter
        )
        badgeContainer.layer.cornerRadius = badgeDiameter / 2
        badgeImageView.frame = badgeContainer.contentView.bounds.insetBy(dx: 7, dy: 7)
    }

    private func applyColors() {
        let borderCG = UIColor.label.withAlphaComponent(0.08).cgColor
        backSheetTwo.backgroundColor = UIColor(REEDColor.stackCardTint(depth: 2)).cgColor
        backSheetTwo.borderColor = borderCG
        backSheetOne.backgroundColor = UIColor(REEDColor.stackCardTint(depth: 1)).cgColor
        backSheetOne.borderColor = borderCG
        frontContainer.backgroundColor = UIColor(REEDColor.plateTint)
        frontContainer.layer.borderColor = borderCG
        metaLabel.textColor = UIColor(REEDColor.metaText)
        excerptLabel.textColor = UIColor(REEDColor.metaText)
        emptyCollectionIconView.tintColor = UIColor(REEDColor.metaText)
        progressTrack.backgroundColor = UIColor.quaternaryLabel.cgColor
        progressFill.backgroundColor = UIColor(REEDColor.accent).cgColor
        fadeLayer.colors = Self.makeFadeColors(using: traitCollection)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        if let slice = REEDCardVignette.nineSlice(
            isDark: isDark,
            cornerRadius: REEDRadius.tile,
            lineWidth: 20,
            blurRadius: 12,
            scale: scale
        ) {
            vignetteLayer.contents = slice.image
            vignetteLayer.contentsCenter = slice.contentsCenter
            vignetteLayer.contentsScale = scale
        }
    }
}

@MainActor
final class CardCellCoverRunner {
    private var epoch = EpochFence()
    private let loaderTask = LatestTask()

    func cancel() {
        epoch.invalidate()
        loaderTask.cancel()
    }

    func load(
        url: URL,
        pixels: CGSize,
        apply: @escaping @MainActor (ImageFiles.CachedAsset) -> Void
    ) {
        let token = epoch.next()
        loaderTask.replace { [weak self] in
            let loaded = await ImageFiles.asset(at: url, covering: pixels)
            guard !Task.isCancelled,
                  let self,
                  self.epoch.accepts(token),
                  let loaded else {
                return
            }
            apply(loaded)
        }
    }
}
