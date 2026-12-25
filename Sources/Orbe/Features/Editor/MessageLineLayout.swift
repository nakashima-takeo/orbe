import AppKit

final class MessageLineLayout: NSObject, NSLayoutManagerDelegate {
  let lineHeight: CGFloat
  let baseline: CGFloat

  init(lineHeight: CGFloat, font: NSFont) {
    self.lineHeight = lineHeight
    baseline = (lineHeight - (font.ascender - font.descender)) / 2 + font.ascender
  }

  // swiftlint:disable:next function_parameter_count
  func layoutManager(
    _ layoutManager: NSLayoutManager,
    shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
    lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
    baselineOffset: UnsafeMutablePointer<CGFloat>, in textContainer: NSTextContainer,
    forGlyphRange glyphRange: NSRange
  ) -> Bool {
    lineFragmentRect.pointee.size.height = lineHeight
    lineFragmentUsedRect.pointee.size.height = lineHeight
    baselineOffset.pointee = baseline
    return true
  }
}
