import AppKit
import SwiftUI

struct HomeExitOrigin: Equatable {
  let card: CGRect
  let inputScroll: HomeInputScroll?
}

struct HomeInputScroll: Equatable {
  let visibleHeight: CGFloat
  let position: CGFloat

  @MainActor
  init?(_ textView: NSTextView?) {
    guard let textView, let visible = textView.enclosingScrollView?.contentView.bounds else {
      return nil
    }
    let hidden = textView.frame.height - visible.height
    guard hidden >= 1 else { return nil }
    visibleHeight = visible.height
    position = min(1, max(0, visible.minY / hidden))
  }
}

extension View {
  func homeExitText(_ motion: HomeExitMotion, textMetrics: HarnessTextMetrics) -> some View {
    modifier(HomeExitTextEffect(motion: motion, textMetrics: textMetrics))
  }
}

private struct HomeExitTextEffect: ViewModifier {
  let motion: HomeExitMotion
  let textMetrics: HarnessTextMetrics

  func body(content: Content) -> some View {
    if let scroll = motion.inputScroll {
      let remaining = motion.textRemaining
      content
        .textRenderer(
          HomeExitTextRenderer(
            scroll: scroll,
            rowHeight: textMetrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight),
            remaining: remaining)
        )
        .visualEffect { content, proxy in
          content.offset(
            y: (HomeExitPart.userTextTop - proxy.frame(in: .scrollView).minY) * remaining)
        }
    } else {
      content
    }
  }
}

private struct HomeExitTextRenderer: TextRenderer {
  let scroll: HomeInputScroll
  let rowHeight: CGFloat
  let remaining: CGFloat

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    guard let first = layout.first, let last = layout.last else { return }
    let top = first.typographicBounds.rect.midY - rowHeight / 2
    let settledHeight = last.typographicBounds.rect.midY + rowHeight / 2 - top
    var window = layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
      .insetBy(dx: -rowHeight, dy: 0)
    window.origin.y = top
    window.size.height = settledHeight + (scroll.visibleHeight - settledHeight) * remaining
    context.clip(to: Path(window))

    let hiddenRows = max(0, CGFloat(layout.count) - scroll.visibleHeight / rowHeight)
    let firstRow = hiddenRows * scroll.position
    for (row, line) in layout.enumerated() {
      let start = first.origin.y + (CGFloat(row) - firstRow) * rowHeight
      var lineContext = context
      lineContext.translateBy(x: 0, y: (start - line.origin.y) * remaining)
      lineContext.draw(line)
    }
  }
}
