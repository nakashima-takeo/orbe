import AppKit

extension MessageTextView {
  override func paste(_ sender: Any?) {
    pastePlainText()
  }

  override func pasteAsPlainText(_ sender: Any?) {
    pastePlainText()
  }

  private func pastePlainText() {
    guard let raw = AppPasteboard.current.string(forType: .string) else { return }
    insertPlainText(raw)
  }

  func insertPlainText(_ raw: String) {
    guard isEditable, !raw.isEmpty else { return }
    let text =
      allowsNewlines
      ? raw
      : raw.replacingOccurrences(of: "\r\n", with: " ", options: .literal)
        .replacingOccurrences(of: "\n", with: " ", options: .literal)
        .replacingOccurrences(of: "\r", with: " ", options: .literal)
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
      return isEditable && AppPasteboard.current.availableType(from: [.string]) != nil
    }
    return super.validateUserInterfaceItem(item)
  }
}
