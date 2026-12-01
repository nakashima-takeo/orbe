import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の画面——本体は、diff を開いていなければ今の PR の概要で、左の列は「概要」の行を選ぶ。ファイルの行を選べば diff に、
/// 「概要」の行を選べば概要に替わる。worktree の今の PR が替われば、前の PR の diff は閉じて、次の PR の概要になる。上段の
/// 現在地は、PR が分かるまでは根だけで、分かれば今の PR の番号と根。
///
/// 壊れると何が起きるか: PR の画面を出しても本体が空のまま・先頭のファイルの差分が勝手に開く。ブランチの PR が替わった後も前の
/// PR の diff が本体に残り、もう今の PR でない diff を見て確かめた気になる。上段の現在地が前の PR の番号のまま残る。
extension PullRequestPaneTests {
  /// 上のバーで PR を出すと、本体は概要で、左の列は「概要」の行を選ぶ（先頭のファイルの diff は開かない）。ファイルの行で
  /// diff へ行き、「概要」の行で概要へ戻る。worktree の今の PR が替わると、前の PR の diff は本体から消え、次の PR の概要が
  /// 出る。
  func testThePullRequestScreenShowsTheOverviewOfTheCurrentPullRequest() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    guard case .overview = hosted.pane.body else { return XCTFail("本体は概要") }
    XCTAssertEqual(panel.selection, .overview)
    XCTAssertFalse(hosted.pane.overviewHost.isHidden)

    openDiff("b.swift", hosted)
    XCTAssertTrue(hosted.pane.overviewHost.isHidden, "差分の間は概要を隠す")
    panel.select(.overview)
    panel.openSelection(.browse)
    guard case .overview = hosted.pane.body else { return XCTFail("「概要」の行で概要へ戻る") }

    openDiff("b.swift", hosted)
    let previous = try XCTUnwrap(panel.state)
    gitHub.number = 10
    panel.refresh()
    pumpMain(
      until: {
        guard case .overview = hosted.pane.body else { return false }
        return panel.state.map { $0 !== previous } ?? false
      }, "次の PR の概要に替わる")
    XCTAssertNil(hosted.pane.diff)
  }

  /// PR の画面の上段の現在地は、PR が分かるまでは根だけで、分かれば今の PR の番号と根。今の PR が替われば、連が上位へ描き直しを
  /// 求め、番号が替わる。
  func testTheLocationOnThePullRequestScreenIsTheCurrentPullRequestAndTheRoot() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    var redraws = 0
    hosted.tab.group.onLocationChange = { redraws += 1 }
    hosted.tab.group.editor.selectScreen(.pullRequest)
    XCTAssertEqual(hosted.tab.group.editorLocation, .root(root), "PR が分かるまでは根だけ")
    pumpMain(
      until: { hosted.tab.group.editorLocation == .pullRequest(number: 9, root: root) }, "今の PR と根")

    redraws = 0
    gitHub.number = 10
    hosted.pane.pullRequest.refresh()
    pumpMain(
      until: { hosted.tab.group.editorLocation == .pullRequest(number: 10, root: root) },
      "次の PR の番号")
    XCTAssertGreaterThan(redraws, 0, "上位へ描き直しを求める")
  }

  /// 左の列のファイルの行 `path` を選んで、その PR の diff を本体に出す（行の押下と同じ口）。
  func openDiff(_ path: String, _ hosted: Hosted) {
    hosted.pane.pullRequest.select(.file(path))
    hosted.pane.pullRequest.openSelection(.browse)
    pumpMain(until: { hosted.pane.diff?.id.path == path }, "前提: 本体に \(path) の diff")
  }
}
