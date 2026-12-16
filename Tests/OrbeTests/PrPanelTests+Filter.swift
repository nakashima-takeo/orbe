import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のパネルの「概要」の行・切り替え・絞り込み——最初の「概要」の選択、コミットへの切り替えで消える列の焦点、字と
/// 「未確認だけ」の絞り込みと、本体のファイルの行を残すこと。PR が替わったら、左の列の見せ方（切り替え・絞り込み・
/// 開閉）を既定に戻し、押し続けて待っていた開きを捨てること。
///
/// 壊れると何が起きるか: PR の画面を出しても左の列で何も選ばれていない。コミットへ切り替えても、消えた列に焦点が残る。
/// 絞り込みがディレクトリの名前にも掛かる。合うファイルがあるのに「一致するファイルがありません。」が出る。「未確認だけ」の
/// 間に `v` を押すと、見ているファイルの行が足元から消え、続けて押したチェックが別の行に当たる。ブランチを切り替えて別の
/// PR になっても、前の PR の絞り込みやコミットの切り替えが残り、次の PR の変更ファイルが一部しか見えない。PR が替わった
/// 直後に、前の PR の列で待っていた開きが走る。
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

  /// タブ切替直前の `willChangeTab()` で両タブの焦点と要求を落とし、`applyTab(.commits)` 後は
  /// `listState` と焦点口が `commitTree` へ委譲される。「変更ファイル」に戻すと、選択が残っている。
  func testSwitchingToCommitsClearsFocusAndDelegatesToCommitTree() throws {
    _ = try shown()
    panel.select(.file("src/b.swift"))
    panel.focusDidChange(true)
    panel.requestFocus()
    XCTAssertTrue(panel.isListFocused)
    XCTAssertTrue(panel.focusRequest)

    panel.willChangeTab()
    panel.applyTab(.commits)
    XCTAssertFalse(panel.isListFocused)
    XCTAssertFalse(panel.focusRequest)
    XCTAssertEqual(panel.listState, .rows)
    XCTAssertEqual(panel.commitTree.commits.count, 2)

    panel.requestFocus()
    XCTAssertTrue(panel.commitTree.wantsFocus)
    XCTAssertTrue(panel.focusRequest)
    XCTAssertFalse(panel.filesFocusRequest)

    panel.willChangeTab()
    panel.applyTab(.files)
    XCTAssertFalse(panel.commitTree.wantsFocus)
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

  /// worktree の今の PR が替わると、絞り込み・フォルダの開閉・説明の開閉・チェックの一覧の開閉・コミットツリーの展開が
  /// 既定に戻り、確定済み PR の切替検知が立つ（タブの復帰はセッション側が行う）。
  func testAnotherPullRequestStartsFromTheDefaultView() throws {
    let previous = try shown()
    panel.toggleFolder(at: try row(.folder("src")), in: panel.layout)
    panel.setFilterText("md")
    panel.toggleUnviewedOnly()
    panel.isDescriptionOpen = true
    panel.isChecksOpen = true
    panel.applyTab(.commits)
    panel.commitTree.expand("c1")

    number = 10
    panel.refresh()
    pumpMain(
      until: {
        self.panel.state.map { $0 !== previous } ?? false && !self.panel.layout.items.isEmpty
      },
      "前提: 次の PR の行が組まれる")
    XCTAssertTrue(panel.consumePullRequestSwitch(), "別 PR への切替を検知する")
    XCTAssertFalse(panel.consumePullRequestSwitch(), "消費後は false に戻る")
    XCTAssertEqual(panel.tab, .commits, "タブの正はセッション側が持ち、パネル単体では書き換えない")
    XCTAssertTrue(panel.commitTree.expanded.isEmpty, "前 PR のコミット展開状態を初期化する")
    XCTAssertEqual(panel.filter, PrFilter())
    XCTAssertEqual(
      Set(
        panel.layout.items.compactMap { if case .file(let path, _, _) = $0 { path } else { nil } }),
      ["src/a/x.swift", "src/a/y.swift", "src/b.swift", "README.md"])
    XCTAssertFalse(panel.isDescriptionOpen)
    XCTAssertFalse(panel.isChecksOpen)
  }

  /// 押し続けて待っている開きは、読み済みの別 PR へ直接替わったとき・PR が無くなって列が消えたときに捨てる
  /// （離しても前の PR の行の開きが走らない）。
  func testAPendingOpenIsDroppedWhenThePullRequestSwitchesOrGoesAway() throws {
    _ = try shown()
    number = 12
    panel.refresh()
    pumpMain(
      until: { self.panel.state?.key.id.number == 12 && self.panel.state?.content != nil },
      "前提: PR #12 を読んでおく")
    let cached = try XCTUnwrap(panel.state)
    number = 9
    panel.refresh()
    pumpMain(
      until: { self.panel.state?.key.id.number == 9 && !self.panel.layout.items.isEmpty },
      "前提: PR #9 へ戻る")

    var opens = 0
    panel.navigation.open = { opens += 1 }
    let list = PrListSource(panel: panel)
    let hold = {
      self.panel.select(.file("src/b.swift"))
      list.perform(RowListKey(action: .up, isRepeat: true), in: self.panel.layout)
    }
    hold()
    list.keyDidRelease()
    XCTAssertEqual(opens, 1, "対: PR が替わらなければ離した後に開く")

    hold()
    number = 12
    panel.refresh()
    pumpMain(until: { self.panel.state === cached }, "前提: 読み済みの別 PR へ直接替わる")
    XCTAssertNotNil(cached.content, "前提: 替わった先の PR は中身を持っている")
    list.keyDidRelease()
    XCTAssertEqual(opens, 1, "別 PR への直接切替で待っていた開きは走らない")

    hold()
    open = false
    panel.refresh()
    pumpMain(
      until: { self.panel.state?.content == nil && self.panel.layout.items.isEmpty },
      "前提: PR が無くなり列が消える")
    list.keyDidRelease()
    XCTAssertEqual(opens, 1, "PR が無くなったとき待っていた開きは走らない")
  }
}
