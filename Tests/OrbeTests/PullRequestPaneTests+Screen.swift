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
  /// 上のバーで PR を出すと、本体は概要の一覧で、左の列は「概要」の行を選ぶ（先頭のファイルの個別 diff は開かない）。ファイルの行で
  /// 個別 diff へ行き、「概要」の行で概要の一覧へ戻る。worktree の今の PR が替わると、前の PR の diff は本体から消え、次の PR の
  /// 概要の一覧が出る。
  func testThePullRequestScreenShowsTheOverviewOfTheCurrentPullRequest() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    let first = try XCTUnwrap(panel.state)
    XCTAssertEqual(hosted.pane.shownDiffList, .pullRequestOverview(first), "本体は概要の一覧")
    XCTAssertNil(hosted.pane.diff, "個別の差分は開かない")
    XCTAssertEqual(panel.selection, .overview)
    XCTAssertTrue(hosted.pane.pullRequestNoticeHost.isHidden)

    openDiff("b.swift", hosted)
    XCTAssertNil(hosted.pane.shownDiffList, "個別の間は一覧でない")
    XCTAssertTrue(hosted.pane.pullRequestNoticeHost.isHidden)
    panel.select(.overview)
    panel.openSelection(.browse)
    XCTAssertEqual(
      hosted.pane.shownDiffList, .pullRequestOverview(first), "「概要」の行で概要の一覧へ戻る")

    openDiff("b.swift", hosted)
    gitHub.number = 10
    panel.refresh()
    pumpMain(
      until: {
        guard let next = panel.state, next !== first else { return false }
        return hosted.pane.shownDiffList == .pullRequestOverview(next)
      }, "次の PR の概要の一覧に替わる")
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

  /// PR あり（概要の一覧を保持しつつ個別 diff を開いている状態、および変更ファイル 0 件の PR）から PR なし・取得失敗へ
  /// 切り替わると、読み込み中は前の表示を残し、答えが確定した時点で保持一覧・個別の両方を手放して案内を出す。
  func testSwitchingToNoPullRequestOrFailureClosesHeldListAndSingleAndShowsNotice() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    let first = try XCTUnwrap(panel.state)
    openDiff("b.swift", hosted)
    let session = hosted.tab.group.editor
    XCTAssertNotNil(session.heldDiffList(on: .pullRequest), "前提: 概要の一覧を保持している")
    XCTAssertNotNil(hosted.pane.diff, "前提: 個別の差分を開いている")

    gitHub.holdsLookups = true
    gitHub.open = false
    panel.refresh()
    XCTAssertEqual(hosted.pane.diff?.id.path, "b.swift", "答えが出るまでは前の PR の表示を残す")
    XCTAssertNotNil(session.heldDiffList(on: .pullRequest))

    gitHub.holdsLookups = false
    gitHub.release()
    pumpMain(
      until: { hosted.pane.diff == nil && session.heldDiffList(on: .pullRequest) == nil },
      "PR なしが確定したら保持一覧と個別の両方を手放す")
    XCTAssertFalse(hosted.pane.pullRequestNoticeHost.isHidden, "PR なしの案内が出る")

    // 変更ファイル 0 件の PR から別 PR の中身取得失敗へ切り替わっても、0 ファイルの概要一覧を手放して案内を出す。
    gitHub.open = true
    gitHub.files = []
    gitHub.number = 11
    panel.refresh()
    pumpMain(
      until: {
        guard let next = panel.state, next !== first else { return false }
        return hosted.pane.shownDiffList == .pullRequestOverview(next)
          && hosted.pane.diffList?.files.isEmpty == true
      }, "前提: 変更ファイル 0 件の PR で概要の一覧が出る")

    gitHub.number = 12
    gitHub.contentFails = true
    panel.refresh()
    pumpMain(
      until: {
        session.heldDiffList(on: .pullRequest) == nil && !hosted.pane.pullRequestNoticeHost.isHidden
      },
      "変更ファイル 0 件の PR から読み込み失敗の PR へ替わると一覧を手放して案内を出す")
  }

  /// push 等で PR の変更ファイルが増減すると、概要の一覧のファイル列が追従し、残る区画の畳み状態を保つ。
  func testPushUpdatingChangedFilesUpdatesTheOverviewListKeepingCollapsedState() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let list = try XCTUnwrap(hosted.pane.diffList)
    let keep = try XCTUnwrap(list.files.first { $0.path == "b.swift" })
    list.setCollapsed(true, of: keep)
    XCTAssertTrue(list.isCollapsed(keep), "前提: b.swift を畳んでいる")

    gitHub.files = ["b.swift", "c.swift"]
    hosted.pane.pullRequest.state?.reload()
    pumpMain(
      until: { list.files.map(\.path) == ["b.swift", "c.swift"] },
      "変更ファイルの増減に概要の一覧が追従する")
    XCTAssertTrue(list.isCollapsed(keep), "残るファイルの畳み状態は保たれる")
  }

  /// 左の列のファイルの行 `path` を選んで、その PR の diff を本体に出す（行の押下と同じ口）。
  func openDiff(_ path: String, _ hosted: Hosted) {
    hosted.pane.pullRequest.select(.file(path))
    hosted.pane.pullRequest.openSelection(.browse)
    pumpMain(until: { hosted.pane.diff?.id.path == path }, "前提: 本体に \(path) の diff")
  }
}
