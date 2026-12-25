import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrPanelTests {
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
