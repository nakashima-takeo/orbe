import AppKit

/// 欄の見えている範囲と組みの位置関係。
extension MessageTextView {
  /// 中身が見えている高さを越え、縦にスクロールできるか。長い貼り付けの直後でも全文を組まないよう、見えている高さを
  /// 少し越える分までだけ組んで判定する。
  var canScrollVertically: Bool {
    guard let scrollView = enclosingScrollView else { return false }
    let visibleHeight = scrollView.contentView.bounds.height
    guard visibleHeight > 0 else { return false }
    if bounds.height > visibleHeight + 1 { return true }
    guard let layout = layoutManager, let container = textContainer, container.size.width > 0 else {
      return false
    }
    let verticalInsets = textContainerInset.height * 2
    layout.ensureLayout(
      forBoundingRect: NSRect(
        x: 0, y: 0, width: container.size.width, height: max(1, visibleHeight - verticalInsets + 2)),
      in: container)
    return layout.usedRect(for: container).height + verticalInsets > visibleHeight + 1
  }

  /// キャレットが先頭の視覚行にあるか（空欄・未レイアウト時は論理改行で判定）。
  var isCaretAtFirstVisualLine: Bool {
    let text = string as NSString
    let length = text.length
    guard length > 0 else { return true }
    let pos = min(selectedRange().location, length)
    guard let layout = layoutManager, let container = textContainer,
      container.size.width > 0
    else {
      return !text.substring(to: pos).contains("\n")
    }
    layout.ensureLayout(for: container)
    let glyphCount = layout.numberOfGlyphs
    guard glyphCount > 0 else { return true }
    if pos == length, layout.extraLineFragmentRect.height > 0 { return false }
    let glyphIndex =
      pos >= length ? glyphCount - 1 : min(layout.glyphIndexForCharacter(at: pos), glyphCount - 1)
    var effectiveRange = NSRange(location: 0, length: 0)
    _ = layout.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effectiveRange)
    return effectiveRange.location == 0
  }
}
