import SwiftUI

// MARK: - Overview
//
// TextFragment renders attributed content as SwiftUI.Text with support for inline
// attachments, links, and selection. It uses a TextBuilder to construct and cache
// Text values, minimizing rebuilds during resize by keying on attachment sizes.
//
// Attachments are represented as placeholder images tagged with AttachmentAttribute. The
// actual attachment views are rendered in an overlay using the resolved Text.Layout
// geometry. Three modifiers are applied at the fragment level:
//
// - TextSelectionBackground renders selection highlights on macOS
// - AttachmentOverlay draws attachments at their run locations with selection-aware dimming
// - TextLinkInteraction handles tap gestures on links
//
// These overlays use backgroundPreferenceValue and overlayPreferenceValue to access
// Text.Layout and render in fragment-local coordinates. Fragment-level overlays enable
// coordinate space isolation and keep scrollable regions interactive.
//
// An ancestor view must define a named coordinate space (.textContainer) for the text
// container. TextFragment uses onGeometryChange to observe the container size and rebuild
// Text when attachment sizes need to change.
//
// TextFragment is used by InlineText and StructuredText (via BlockContent) to render
// attributed content with inline attachments, links, and selection.

struct TextFragment<Content: AttributedStringProtocol>: View {
  @Environment(\.textEnvironment) private var textEnvironment
  @State private var builders = Builders()

  private let content: Content

  init(_ content: Content) {
    self.content = content
  }

  var body: some View {
    // Built while the body runs, so the first layout already has the text; see `StructuredText.body`.
    let textBuilder = builders.builder(for: content, environment: textEnvironment)
    textBuilder.text
      .customAttribute(TextFragmentAttribute())
      .textRenderer(HighlightTextRenderer())
      .onGeometryChange(for: CGSize?.self, of: \.textContainerSize) { size in
        guard let size else { return }
        textBuilder.sizeChanged(size, environment: textEnvironment)
      }
      .modifier(TextSelectionBackground())
      .modifier(AttachmentOverlay(attachments: content.attachments()))
      .modifier(TextLinkInteraction())
  }

  @MainActor private final class Builders {
    private var content: Content?
    private var environment: TextEnvironmentValues?
    private var textBuilder: TextBuilder?

    func builder(for content: Content, environment: TextEnvironmentValues) -> TextBuilder {
      if let textBuilder,
         let shown = self.content,
         shown == content,
         self.environment == environment {
        return textBuilder
      }
      let textBuilder = TextBuilder(content, environment: environment)
      self.content = content
      self.environment = environment
      self.textBuilder = textBuilder
      return textBuilder
    }
  }
}

struct HighlightRunAttribute: TextAttribute {
  let color: Color
}

struct HighlightTextRenderer: TextRenderer {
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      var activeColor: Color?
      var activeRect: CGRect?

      for run in line {
        let runColor = run[HighlightRunAttribute.self]?.color
        if let runColor {
          let runRect = run.typographicBounds.rect
          if activeColor == runColor, let currentRect = activeRect {
            activeRect = currentRect.union(runRect)
          } else {
            flushHighlight(rect: activeRect, color: activeColor, in: &context)
            activeColor = runColor
            activeRect = runRect
          }
        } else {
          flushHighlight(rect: activeRect, color: activeColor, in: &context)
          activeColor = nil
          activeRect = nil
        }
      }

      flushHighlight(rect: activeRect, color: activeColor, in: &context)
    }

    for line in layout {
      for run in line {
        context.draw(run)
      }
    }
  }

  private func flushHighlight(
    rect: CGRect?,
    color: Color?,
    in context: inout GraphicsContext
  ) {
    guard let rect, let color else {
      return
    }
    let path = Path(
      roundedRect: rect.insetBy(dx: -1.5, dy: 0),
      cornerRadius: 3
    )
    context.fill(path, with: .color(color))
  }
}

struct TextFragmentAttribute: TextAttribute {
}

extension Text.Layout {
  var isTextFragment: Bool {
    first?.first?[TextFragmentAttribute.self] != nil
  }
}

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
  static var textContainer: NamedCoordinateSpace {
    .named("textContainer")
  }
}

extension GeometryProxy {
  fileprivate var textContainerSize: CGSize? {
    bounds(of: .textContainer)?.size
  }
}
