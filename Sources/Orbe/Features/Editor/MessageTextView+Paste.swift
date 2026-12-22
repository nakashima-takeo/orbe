import AppKit

/// 貼り付け。どの経路でも書式を持ち込まず、クリップボードの文字列だけを入れる。
extension MessageTextView {
  override func paste(_ sender: Any?) {
    pastePlainText()
  }

  override func pasteAsPlainText(_ sender: Any?) {
    pastePlainText()
  }

  /// クリップボードの文字列を欄の属性で選択範囲へ入れる。1 回の貼り付けを 1 回の取り消し単位にし、単一行モードでは改行を
  /// 空白にする。文字列が無ければ何もしない。
  private func pastePlainText() {
    guard isEditable, let raw = AppPasteboard.current.string(forType: .string), !raw.isEmpty else {
      return
    }
    let text =
      allowsNewlines
      ? raw
      : raw.replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
    confirmComposition()
    breakUndoCoalescing()
    let range = selectedRange()
    guard shouldChangeText(in: range, replacementString: text) else { return }
    textStorage?.replaceCharacters(
      in: range, with: NSAttributedString(string: text, attributes: attributes))
    didChangeText()
    let caret = NSRange(location: range.location + (text as NSString).length, length: 0)
    setSelectedRange(caret)
    scrollRangeToVisible(caret)
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)) {
      return isEditable && AppPasteboard.current.string(forType: .string)?.isEmpty == false
    }
    return super.validateUserInterfaceItem(item)
  }
}
