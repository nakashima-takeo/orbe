import AppKit

@MainActor
final class HarnessTextMeasurer {
  static let shared = HarnessTextMeasurer()

  private let storage = NSTextStorage()
  private let layoutManager = NSLayoutManager()
  private let container: NSTextContainer
  private let lineLayout: HarnessLineLayoutDelegate

  private init() {
    let font = Theme.Typography.harnessMdBody
    let lineHeight = font.pointSize * Theme.Typography.harnessMdBodyLineHeight
    container = NSTextContainer(
      size: NSSize(
        width: HarnessSelectableTextView.unconstrainedWidth,
        height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    container.lineBreakMode = .byWordWrapping
    lineLayout = HarnessLineLayoutDelegate(lineHeight: lineHeight, font: font)
    layoutManager.backgroundLayoutEnabled = false
    layoutManager.delegate = lineLayout
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
  }

  // swiftlint:disable:next function_parameter_count
  func measure(
    attributedString: NSAttributedString,
    width: CGFloat,
    lineHeight: CGFloat,
    baseFont: NSFont,
    textMetrics: HarnessTextMetrics,
    showsCaret: Bool,
    endsWithCodeChip: Bool
  ) -> CGSize {
    lineLayout.update(lineHeight: lineHeight, font: baseFont)
    container.size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
    storage.setAttributedString(attributedString)
    return HarnessTextLayoutManager.measureLayout(
      layoutManager: layoutManager,
      in: container,
      textMetrics: textMetrics,
      showsCaret: showsCaret,
      endsWithCodeChip: endsWithCodeChip
    )
  }
}
