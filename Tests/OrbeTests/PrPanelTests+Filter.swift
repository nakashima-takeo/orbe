import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のパネルの「概要」の行・切り替え・絞り込み——最初の「概要」の選択、コミットへの切り替えで消える列の焦点、字と
/// 「未確認だけ」の絞り込みと、本体のファイルの行を残すこと。PR が替わったら、左の列の見せ方（切り替え・絞り込み・
/// 開閉）を既定に戻すこと。
///
/// 壊れると何が起きるか: PR の画面を出しても左の列で何も選ばれていない。コミットへ切り替えても、消えた列に焦点が残る。
/// 絞り込みがディレクトリの名前にも掛かる。合うファイルがあるのに「一致するファイルがありません。」が出る。「未確認だけ」の
/// 間に `v` を押すと、見ているファイルの行が足元から消え、続けて押したチェックが別の行に当たる。ブランチを切り替えて別の
/// PR になっても、前の PR の絞り込みやコミットの切り替えが残り、次の PR の変更ファイルが一部しか見えない。
extension PrPanelTests {
  /// 行の組が初めてできたとき、本体に PR の diff が無く、何も選んでいなければ「概要」の行を選ぶ。本体に diff があれば選ばない。
  func testTheOverviewRowIsSelectedWhenTheRowsFirstAppear() throws {
    _ = try shown()
    XCTAssertEqual(panel.layout.id(at: 0), .overview, "先頭は「概要」の行")
    XCTAssertEqual(panel.selection, .overview)

    let other = PrPanel(root: repo.root, source: source)
    other.diffPath = "README.md"
    show(other)
    pumpMain(until: { !other.layout.items.isEmpty }, "前提: 行が組まれる")
    XCTAssertNil(other.selection, "本体に diff があれば選ばない")
    hide(other)
  }

  /// 「コミット」へ切り替えると、変更ファイルの列が消える前に知らせ、焦点の要求を捨て、一覧の状態は「無い」になる。
  /// 「変更ファイル」に戻すと、選択が残っている。
  func testSwitchingToCommitsClosesTheFilesList() throws {
    _ = try shown()
    var closings = 0
    panel.onFocusWillClose = { closings += 1 }
    panel.select(.file("src/b.swift"))
    panel.requestFocus()

    panel.show(.commits)
    XCTAssertEqual(closings, 1)
    XCTAssertFalse(panel.focusRequest)
    XCTAssertEqual(panel.listState, .none)
    XCTAssertEqual(panel.commitLayout.items.count, 2)

    panel.show(.files)
    XCTAssertEqual(panel.listState, .rows)
    XCTAssertEqual(panel.selection, .file("src/b.swift"))
  }

  /// 字は名前（パスの最後の段）に大小を区別せずに掛かり、残ったファイルと親のフォルダだけが残る。条件を外すと戻る。
  func testTheFilterTextKeepsMatchingNamesAndTheirFolders() throws {
    _ = try shown()
    panel.setFilterText("X.SW")
    XCTAssertEqual(
      panel.layout.items.indices.map(panel.layout.id(at:)),
      [.overview, .folder("src/a"), .file("src/a/x.swift")])
    panel.setFilterText("a")
    XCTAssertNil(panel.layout.index[.file("src/a/x.swift")], "ディレクトリの名前には掛けない")

    panel.setFilterText("")
    XCTAssertNotNil(panel.layout.index[.file("README.md")])
  }

  /// 「未確認だけ」の間に確認済みにしたファイルは消えるが、本体に出しているファイルの行は残り、本体がほかへ移ると消える。
  /// 押した行が消えても、押した行と後継の行を錨として返す。
  func testUnviewedOnlyKeepsTheShownFileUntilTheBodyMovesOn() throws {
    _ = try shown()
    panel.toggleUnviewedOnly()
    XCTAssertNil(panel.layout.index[.file("src/a/x.swift")], "確認済みは出さない")
    panel.diffPath = "src/b.swift"

    let anchor = panel.press(try row(.file("src/a/y.swift")), .viewed, in: panel.layout)
    XCTAssertEqual(anchor?.pressed, .file("src/a/y.swift"))
    XCTAssertEqual(anchor?.successor, .file("src/b.swift"))
    XCTAssertNil(panel.layout.index[.file("src/a/y.swift")], "確認済みにしたファイルは消える")

    panel.press(try row(.file("src/b.swift")), .viewed, in: panel.layout)
    XCTAssertNotNil(panel.layout.index[.file("src/b.swift")], "本体のファイルは残る")
    panel.diffPath = nil
    XCTAssertNil(panel.layout.index[.file("src/b.swift")], "本体がほかへ移ると消える")
  }

  /// 「一致するファイルがありません。」は、条件に合うファイルの有無で決まる——合うファイルを本体に出していても、合う
  /// ファイルのフォルダを畳んでも出さず、本体のファイルを残しているだけの間は出す。
  func testNoMatchesFollowsTheMatchingFilesNotTheShownRows() throws {
    _ = try shown()
    panel.setFilterText("x.swift")
    panel.diffPath = "src/a/x.swift"
    XCTAssertFalse(panel.matchesNothing, "合うファイルを本体に出している")
    panel.toggleFolder(at: try row(.folder("src/a")), in: panel.layout)
    XCTAssertNil(panel.layout.index[.file("src/a/x.swift")], "前提: 合うファイルのフォルダを畳む")
    XCTAssertFalse(panel.matchesNothing, "合うファイルのフォルダを畳んでいる")

    panel.setFilterText("zzz")
    XCTAssertNotNil(panel.layout.index[.file("src/a/x.swift")], "前提: 本体のファイルは残る")
    XCTAssertTrue(panel.matchesNothing, "本体のファイルを残しているだけ")
  }

  /// worktree の今の PR が替わると、左の列の切り替え（変更ファイルかコミットか）・絞り込み・フォルダの開閉・説明の開閉・チェックの一覧の開閉は
  /// 既定に戻り、次の PR の変更ファイルが全部並ぶ。
  func testAnotherPullRequestStartsFromTheDefaultView() throws {
    let previous = try shown()
    panel.toggleFolder(at: try row(.folder("src")), in: panel.layout)
    panel.setFilterText("md")
    panel.toggleUnviewedOnly()
    panel.isDescriptionOpen = true
    panel.isChecksOpen = true
    panel.show(.commits)

    number = 10
    panel.refresh()
    pumpMain(
      until: {
        self.panel.state.map { $0 !== previous } ?? false && !self.panel.layout.items.isEmpty
      },
      "前提: 次の PR の行が組まれる")
    XCTAssertEqual(panel.tab, .files)
    XCTAssertEqual(panel.filter, PrFilter())
    XCTAssertEqual(
      Set(
        panel.layout.items.compactMap { if case .file(let path, _, _) = $0 { path } else { nil } }),
      ["src/a/x.swift", "src/a/y.swift", "src/b.swift", "README.md"])
    XCTAssertFalse(panel.isDescriptionOpen)
    XCTAssertFalse(panel.isChecksOpen)
  }
}
