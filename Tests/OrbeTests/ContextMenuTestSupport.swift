import AppKit
import XCTest

@testable import Orbe

/// 右クリックのメニューを、画面に出さずに組んで読み、項目を選ぶ。項目の文言は日本語で確かめる。
extension OrbeTestCase {
  func title(_ key: L10nKey) -> String { L10n.string(key, .ja) }

  /// 面の文言を日本語にする。
  @MainActor
  func showInJapanese(_ pane: EditorPaneView) {
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
  }

  /// `view` の座標の点を右クリックして出るメニュー（出なければ nil）。
  @MainActor
  func rightClick(_ view: NSView, at point: NSPoint) -> NSMenu? {
    view.menu(for: view.mouseEvent(.rightMouseDown, at: point))
  }

  /// スクロールしていないツリーの行 `row` の、横の位置 `x` の点（左の列の host の座標）。
  func treeRowPoint(_ row: Int, x: CGFloat = 80) -> NSPoint {
    NSPoint(
      x: x,
      y: Theme.Layout.editorTreeField + 2 * Theme.Layout.editorTreeTopPad
        + Theme.Layout.editorRow * (CGFloat(row) + 0.5))
  }

  /// 区切り線で分けた組ごとの項目。
  @MainActor
  func groups(_ menu: NSMenu) -> [[String]] {
    menu.items.split(omittingEmptySubsequences: false, whereSeparator: \.isSeparatorItem)
      .map { $0.map(\.title) }
  }

  /// 文言が `key` の項目を選ぶ。
  @MainActor
  func choose(
    _ key: L10nKey, in menu: NSMenu, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let index = menu.indexOfItem(withTitle: title(key))
    guard index >= 0 else { return XCTFail("項目 \(title(key)) が無い", file: file, line: line) }
    menu.performActionForItem(at: index)
  }

  /// `view` のすぐ後ろに、届いた右クリックを数える view を置く。
  @MainActor
  func countRightClicks(behind view: NSView) throws -> RightClickCounter {
    let parent = try XCTUnwrap(view.superview)
    let counter = RightClickCounter(frame: parent.bounds)
    parent.addSubview(counter, positioned: .below, relativeTo: view)
    return counter
  }
}

/// 届いた右クリックを数えて、そこで終える view。
final class RightClickCounter: NSView {
  private(set) var count = 0
  override func rightMouseDown(with event: NSEvent) { count += 1 }
}
