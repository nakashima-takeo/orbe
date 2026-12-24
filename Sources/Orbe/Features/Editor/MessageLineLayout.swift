import AppKit

/// 行の高さを決めた欄の行の組み方。字の在るどの行の断片も決めた高さにし、主の字体の字（上端から下端まで）を行の上下の中央に
/// 置く。段落の行の高さの上限は、代わりの字体の字（タイ文字など）が伸ばす行の高さを止めないので、断片をここで決める。
final class MessageLineLayout: NSObject, NSLayoutManagerDelegate {
  let lineHeight: CGFloat
  /// 行の上端から baseline までの距離。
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
