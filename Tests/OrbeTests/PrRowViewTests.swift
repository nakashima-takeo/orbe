import AppKit
import XCTest

@testable import Orbe

/// PR のパネルの行——字は中身の同一性が変わったときだけ組み、描く事実（確認済みの数・ツリーかリストか・言語）のどれが
/// 変わっても組み直す。フォルダの行は、連なりの段を前の段と最後の段に分けて描く。
///
/// 壊れると何が起きるか: チェックを押しても行の印が前の姿のまま。言語を切り替えても「概要」の行が前の言語のまま。リストに
/// してもファイルの行にディレクトリが出ない。連なりの行の名前が最後の段だけになる。
@MainActor
final class PrRowViewTests: OrbeTestCase {
  private func check(_ view: PrRowView) -> PrRowView.Check? {
    switch view.content {
    case .folder(let folder)?: folder.check
    case .file(let file)?: file.check
    default: nil
    }
  }

  /// 「概要」の行は、言語が変われば組み直す。
  func testTheOverviewRowIsRebuiltWhenTheLanguageChanges() {
    let view = PrRowView(frame: .zero)
    view.show(.overview, facts: .init(viewed: 0, asTree: true), language: .ja, emoji: nil)
    XCTAssertEqual(view.accessibilityLabel(), L10n.string(.editorPrOverview, .ja))
    view.show(.overview, facts: .init(viewed: 0, asTree: true), language: .en, emoji: nil)
    XCTAssertEqual(view.accessibilityLabel(), L10n.string(.editorPrOverview, .en))
  }

  /// フォルダとファイルの行は、確認済みが変わればチェックの姿を組み直す。ファイルの行は、リストにすればディレクトリを出す。
  /// 連なりの行は、前の段と最後の段を分けて持ち、チェックの説明に「済/全」を出す。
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
