import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 結果の行の右クリックのメニュー——一致の行は検索した時点の文字列と位置を、見出しの行はファイルを対象にする。メニューを
/// 開いている間に結果が動いても、枠は同じ一致に付いていく。
///
/// 壊れると何が起きるか。「一致した行をコピー」が、画面に出ている文字列と違う文字列や、途中で切れた行を渡す。エージェントへ
/// 渡した行番号が 1 行ずれる。メニューを開いている間に結果が減ると、対象でない一致に枠が付く。
extension ProjectSearchPaneTests {
  /// 結果の行 `row` を右クリックして出るメニュー。
  private func menu(_ hosted: Hosted, row: Int) throws -> NSMenu {
    let point = NSPoint(x: 20, y: (CGFloat(row) + 0.5) * Theme.Layout.editorSearchRow)
    return try XCTUnwrap(rightClick(try list(hosted), at: point), "メニューが出る")
  }

  /// 枠の付いた行。
  private func framed(_ hosted: Hosted) throws -> [Int] {
    try list(hosted).subviews.compactMap { $0 as? SearchResultRowView }
      .filter { $0.isMenuTarget && !$0.isHidden }.compactMap(\.row)
  }

  private func copied(_ key: L10nKey, from menu: NSMenu) throws -> String? {
    try choose(key, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

  /// 一致した行は、検索した後にファイルが書き換わっても、検索した時点の文字列を前後の空白を除いてコピーする。全文を
  /// 持たない長い行では、欠けた文字列を渡さないよう「一致した行をコピー」を出さない。
  func testAMatchCopiesItsLineAsItWasSearched() throws {
    let long = "needle " + String(repeating: "x", count: SearchMatch.maxLineText)
    let hosted = try host(["a/b.txt": "one\r\n\t needle here  \r\n", "z/long.txt": long])
    showInJapanese(hosted.pane)
    searchAll(hosted, "needle")
    try hosted.repo.write("a/b.txt", "rewritten\n")

    let match = try menu(hosted, row: 1)
    XCTAssertEqual(
      groups(match),
      [
        [
          .editorMenuEnterReferenceInTerminal, .editorMenuCopyMatchedLine,
          .editorMenuCopyPathWithLine,
        ].map(title)
      ])
    XCTAssertEqual(try copied(.editorMenuCopyMatchedLine, from: match), "needle here")
    XCTAssertEqual(try copied(.editorMenuCopyPathWithLine, from: match), "a/b.txt:2")
    XCTAssertEqual(
      groups(try menu(hosted, row: 3)),
      [[.editorMenuEnterReferenceInTerminal, .editorMenuCopyPathWithLine].map(title)], "長い行")
    XCTAssertNil(hosted.search.selection, "選択は動かない")
  }

  /// 見出しの「すべて折りたたむ」は、畳まれていないファイルがあるときだけ出て、選ぶまでに全部が畳まれていても、逆に開かない。
  func testAFileRowCollapsesAllAndNeverExpands() throws {
    let hosted = try host(["a/b.txt": "needle\n", "z/c.txt": "needle\n"])
    showInJapanese(hosted.pane)
    searchAll(hosted, "needle")
    let reveal = title(.editorMenuRevealInFinder)
    let copying = [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title)

    let file = try menu(hosted, row: 0)
    XCTAssertEqual(groups(file), [[reveal, title(.editorCollapseAll)], copying])
    XCTAssertEqual(try copied(.editorMenuCopyRelativePath, from: file), "a/b.txt")
    for _ in 0..<2 {
      try choose(.editorCollapseAll, in: file)
      XCTAssertEqual(hosted.search.collapsed, ["a/b.txt", "z/c.txt"])
    }
    XCTAssertEqual(groups(try menu(hosted, row: 0)), [[reveal], copying], "全部が畳まれている")
  }

  /// 枠はメニューを開いている間だけ付き、前の一致が消えて行がずれれば同じ一致に付いていき、その一致が消えれば外れる。
  func testTheFrameFollowsTheMatchWhileTheMenuIsOpen() throws {
    let hosted = try host(["a.txt": "needle 1\nneedle 2\nneedle 3\n"])
    let document = try open(hosted, "a.txt")
    searchAll(hosted, "needle")
    let menu = try menu(hosted, row: 2)
    XCTAssertEqual(try framed(hosted), [])
    menu.delegate?.menuWillOpen?(menu)
    XCTAssertEqual(try framed(hosted), [2])
    menu.delegate?.menuDidClose?(menu)
    XCTAssertEqual(try framed(hosted), [])

    menu.delegate?.menuWillOpen?(menu)
    let list = try list(hosted)
    replace(document, NSRange(location: 0, length: 6), with: "xxxxxx")
    pumpMain(until: { list.rowCount == 3 }, "1 つ目の一致が消える")
    XCTAssertEqual(try framed(hosted), [1])
    replace(document, NSRange(location: 9, length: 6), with: "xxxxxx")
    pumpMain(until: { list.rowCount == 2 }, "2 つ目の一致が消える")
    XCTAssertEqual(try framed(hosted), [])
  }
}
