import AppKit
import XCTest

@testable import Orbe

extension OrbeTestCase {
  func title(_ key: L10nKey) -> String { L10n.string(key, .ja) }

  @MainActor
  func showInJapanese(_ pane: EditorPaneView) {
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
  }

  @MainActor
  func rightClick(_ view: NSView, at point: NSPoint) -> NSMenu? {
    view.menu(for: view.mouseEvent(.rightMouseDown, at: point))
  }

  func treeRowPoint(_ row: Int, x: CGFloat = 80) -> NSPoint {
    NSPoint(
      x: x,
      y: Theme.Layout.editorTreeField + 2 * Theme.Layout.editorTreeTopPad
        + Theme.Layout.editorRow * (CGFloat(row) + 0.5))
  }

  @MainActor
  func groups(_ menu: NSMenu) -> [[String]] {
    menu.items.split(omittingEmptySubsequences: false, whereSeparator: \.isSeparatorItem)
      .map { $0.map(\.title) }
  }

  @MainActor
  func choose(
    _ key: L10nKey, in menu: NSMenu, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let index = menu.indexOfItem(withTitle: title(key))
    guard index >= 0 else { return XCTFail("項目 \(title(key)) が無い", file: file, line: line) }
    menu.performActionForItem(at: index)
  }

  @MainActor
  func countRightClicks(behind view: NSView) throws -> RightClickCounter {
    let parent = try XCTUnwrap(view.superview)
    let counter = RightClickCounter(frame: parent.bounds)
    parent.addSubview(counter, positioned: .below, relativeTo: view)
    return counter
  }
}

final class RightClickCounter: NSView {
  private(set) var count = 0
  override func rightMouseDown(with event: NSEvent) { count += 1 }
}
