import AppKit
import XCTest

@testable import Orbe

@MainActor
final class PrRowViewTests: OrbeTestCase {
  private func check(_ view: PrRowView) -> PrRowView.Check? {
    switch view.content {
    case .folder(let folder)?: folder.check
    case .file(let file)?: file.check
    default: nil
    }
  }

  func testFolderAndFileRowsAreRebuiltWhenTheirViewedOrViewChanges() {
    let view = PrRowView(frame: .zero)
    let folder = PrLayout.Item.folder(
      path: "src/agent", names: ["src", "agent"], depth: 0, isOpen: true,
      files: ["src/agent/a", "src/agent/b"])
    view.show(folder, facts: .init(viewed: 1, asTree: true), language: .ja, emoji: nil)
    XCTAssertEqual(check(view), .partial)
    guard case .folder(let row)? = view.content else { return XCTFail("フォルダの行") }
    XCTAssertNotNil(row.prefix, "前の段")
    XCTAssertEqual(row.viewed, L10n.format(.editorPrViewedCount, .ja, 1, 2))
    view.show(folder, facts: .init(viewed: 2, asTree: true), language: .ja, emoji: nil)
    XCTAssertEqual(check(view), .on, "配下が全部確認済み")

    let file = PrLayout.Item.file(path: "src/a", change: .modified, depth: 1)
    view.show(file, facts: .init(viewed: 0, asTree: true), language: .ja, emoji: nil)
    XCTAssertEqual(check(view), .off)
    view.show(file, facts: .init(viewed: 1, asTree: true), language: .ja, emoji: nil)
    XCTAssertEqual(check(view), .on, "確認済みにした")
    view.show(file, facts: .init(viewed: 1, asTree: false), language: .ja, emoji: nil)
    guard case .file(let fileRow)? = view.content else { return XCTFail("ファイルの行") }
    XCTAssertNotNil(fileRow.directory, "リストならディレクトリを出す")
  }
}
