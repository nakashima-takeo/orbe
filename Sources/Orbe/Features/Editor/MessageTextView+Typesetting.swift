import AppKit

extension MessageTextView {
  struct Typesetting {
    let metrics: Metrics
    let textLineHeight: CGFloat
    let verticalInset: CGFloat
    let typeAttributes: [NSAttributedString.Key: Any]
    let lineLayout: MessageLineLayout?

    var attributes: [NSAttributedString.Key: Any] {
      typeAttributes.merging([.foregroundColor: Theme.Color.textPrimary]) { type, _ in type }
    }

    init(metrics: Metrics) {
      self.metrics = metrics
      textLineHeight =
        metrics.lineHeight ?? NSLayoutManager().defaultLineHeight(for: metrics.font)
      verticalInset = (metrics.height - textLineHeight) / 2
      guard let lineHeight = metrics.lineHeight else {
        typeAttributes = [.font: metrics.font]
        lineLayout = nil
        return
      }
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = lineHeight
      paragraph.maximumLineHeight = lineHeight
      typeAttributes = [.font: metrics.font, .paragraphStyle: paragraph]
      lineLayout = MessageLineLayout(lineHeight: lineHeight, font: metrics.font)
    }
  }
}
