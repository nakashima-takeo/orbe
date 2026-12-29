import AppKit
import SwiftUI

struct HomeExitOrigin: Equatable {
  let card: CGRect
  let inputScroll: HomeInputScroll?
}

struct HomeInputScroll: Equatable {
  let visibleHeight: CGFloat
  let hiddenHeight: CGFloat
  let offset: CGFloat

  @MainActor
  init?(_ textView: NSTextView?) {
    guard let textView, let visible = textView.enclosingScrollView?.contentView.bounds else {
      return nil
    }
    let hidden = textView.frame.height - visible.height
    guard hidden >= 1 else { return nil }
    visibleHeight = visible.height
    hiddenHeight = hidden
    offset = min(hidden, max(0, visible.minY))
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
      let rowHeight = textMetrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight)
      let turnRowHeight =
        textMetrics.length(Theme.Typography.harnessUserBody.pointSize)
        * Theme.Typography.harnessUserBodyLineHeight
      let scrolled = (scroll.offset / rowHeight * turnRowHeight).rounded()
      content
        .textRenderer(
          HomeExitTextRenderer(
            scroll: scroll, rowHeight: rowHeight, scrolled: scrolled, remaining: remaining)
        )
        .visualEffect { content, proxy in
          content.offset(
            y: (HomeExitPart.userTextTop - proxy.frame(in: .scrollView).minY - scrolled)
              * remaining)
        }
    } else {
      content
    }
  }
}

private struct HomeExitTextRenderer: TextRenderer {
  let scroll: HomeInputScroll
  let rowHeight: CGFloat
  let scrolled: CGFloat
  let remaining: CGFloat

  var displayPadding: EdgeInsets {
    EdgeInsets(top: rowHeight, leading: rowHeight, bottom: rowHeight, trailing: rowHeight)
  }

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    guard let first = layout.first, let last = layout.last else { return }
    let top = first.typographicBounds.rect.midY - rowHeight / 2
    let settledHeight = last.typographicBounds.rect.midY + rowHeight / 2 - top
    var window = layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
      .insetBy(dx: -rowHeight, dy: 0)
    window.origin.y = top + scrolled * remaining
    window.size.height = settledHeight + (scroll.visibleHeight - settledHeight) * remaining
    context.clip(to: Path(window))

    let hiddenRows = max(0, CGFloat(layout.count) - scroll.visibleHeight / rowHeight)
    let firstRow = hiddenRows * scroll.offset / scroll.hiddenHeight
    for (row, line) in layout.enumerated() {
      let start = first.origin.y + (CGFloat(row) - firstRow) * rowHeight + scrolled
      let shift = (start - line.origin.y) * remaining
      var lineContext = context
      lineContext.translateBy(x: 0, y: (shift * 2).rounded() / 2)
      lineContext.draw(line)
    }
  }
}
