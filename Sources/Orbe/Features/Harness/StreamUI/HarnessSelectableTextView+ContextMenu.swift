import AppKit
import OrbeEditorCore
import SwiftUI

/// コピーとリンク操作だけの右クリックメニュー。項目は開いた時点の文字列と URL を持ち、開いている間の画面更新に影響されない。
extension HarnessSelectableTextView {
  func applyMenuContext(from environment: EnvironmentValues) {
    responseCopy = environment.harnessResponseCopy
    localization = environment.localization
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let localPoint = convert(event.locationInWindow, from: nil)
    let linkItems = linkMenuItems(at: localPoint)
    if linkItems.isEmpty { selectWordOutsideSelection(at: localPoint) }

    let selectedText = selectedPlainText()
    var copyItems = [
      ActionMenu.Item(localization.string(.menuCopy), !selectedText.isEmpty) {
        AppPasteboard.copy(selectedText)
      }
    ]
    if let responseCopy {
      copyItems.append(
        ActionMenu.Item(localization.string(.harnessCopyResponse), true) { responseCopy.perform() })
    }
    guard (linkItems + copyItems).contains(where: \.isEnabled) else { return nil }
    let menu = ActionMenu.make([linkItems, copyItems])
    menu.automaticallyInsertsWritingToolsItems = false
    return menu
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    menu.removeAutoFillItems()
  }

  /// 選択の外の文字の上なら、その語を選ぶ。別の場所の選択を残さないよう、フォーカスを取れたときだけ選ぶ。
  private func selectWordOutsideSelection(at localPoint: NSPoint) {
    guard let window, let container = textContainer,
      let character = harnessLayoutManager.characterIndex(
        onGlyphAt: localPoint, in: container, origin: textContainerOrigin),
      !selectedRanges.contains(where: { NSLocationInRange(character, $0.rangeValue) }),
      window.makeFirstResponder(self)
    else { return }
    setSelectedRange(
      selectionRange(
        forProposedRange: NSRange(location: character, length: 0), granularity: .selectByWord))
  }
}
