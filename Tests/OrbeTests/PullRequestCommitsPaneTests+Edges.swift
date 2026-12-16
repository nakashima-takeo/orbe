import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR コミットタブの境界・復旧・切替シナリオ——キャッシュ済み PR 直接切替でのフォーカス保持、
/// 両スロット空からの切替・消失、`S1 -> .reading -> S1` 復帰での `activeDisplay` 復元、
/// force-push 消滅 OID の新先頭切替、未 fetch からの 3 経路復帰、列外押下による間引き破棄。
extension PullRequestCommitsPaneTests {
  /// キャッシュ済み PR（`S2.content != nil`）へコミット列フォーカス中に直接切り替えても焦点が窓へ落ちず本文へ退避され、
  /// 変更ファイルタブの `S2` 概要一覧へ復帰する。
  func testCachedPullRequestDirectSwitchReclaimsCommitTreeFocusToBody() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "a.txt", content: "v1\n", message: "first")
    let c2 = try commitFile(repo, path: "b.txt", content: "v2\n", message: "second")

    gitHub.base = base
    gitHub.head = c2
    gitHub.files = ["a.txt", "b.txt"]
    gitHub.commits = [.init(oid: c1, headline: "first"), .init(oid: c2, headline: "second")]
    // 先に PR #22 を開いて PullRequestState をキャッシュ済み（content != nil）にしてから PR #21 へ移る。
    gitHub.number = 22
    let hosted = host(repo)
    let pane = hosted.pane
    let cachedS2 = try XCTUnwrap(hosted.panel.state)
    XCTAssertNotNil(cachedS2.content, "前提: PR #22 の中身がキャッシュ済み")

    gitHub.number = 21
    hosted.panel.refresh()
    pumpMain(
      until: { hosted.panel.state.map { $0 !== cachedS2 && $0.content != nil } ?? false },
      "前提: PR #21 へ移る")
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits && hosted.commitList.window != nil
          && pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: PR #21 のコミットタブ表示")
    hosted.window.makeFirstResponder(hosted.commitList)
    pumpMain(until: { hosted.panel.commitTree.isFocused }, "前提: コミット列に焦点")

    gitHub.number = 22
    hosted.panel.refresh()
    pumpMain(
      until: {
        hosted.panel.state === cachedS2 && hosted.panel.tab == .files
          && pane.shownDiffList == .pullRequestOverview(cachedS2)
      }, "キャッシュ済み PR #22 の変更ファイルタブ・概要一覧へ復帰する")
    XCTAssertNil(hosted.tab.group.editor.diffList(in: .pullRequestCommit))
    XCTAssertFalse(hosted.window.firstResponder === hosted.window, "焦点が窓へ落ちない")
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "焦点が本文へ退避される")
  }

  /// 両スロット空のまま `.commits` にいる 0 コミット PR から別 PR・PR 消失へ遷移しても `.files` へ復帰する。
  func testEmptySlotCommitTabResetsOnSwitchAndDisappearance() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    gitHub.base = base
    gitHub.head = base
    gitHub.files = ["a.txt"]
    gitHub.commits = []
    gitHub.number = 23

    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    hosted.panel.onSelectTab(.commits)
    editor.closeDiff(in: .pullRequest)
    XCTAssertEqual(hosted.panel.tab, .commits)
    XCTAssertNil(editor.pullRequestState, "前提: 両スロット空で .commits モード")

    gitHub.number = 24
    hosted.panel.refresh()
    pumpMain(
      until: { hosted.panel.state?.key.id.number == 24 && hosted.panel.tab == .files },
      "別 PR への切替で .files へ戻る")

    hosted.panel.onSelectTab(.commits)
    editor.closeDiff(in: .pullRequest)
    gitHub.open = false
    hosted.panel.refresh()
    pumpMain(
      until: {
        if case .noPullRequest = hosted.panel.pullRequest.answer {
          hosted.panel.tab == .files
        } else {
          false
        }
      }, "PR 消失でも .files へ戻る")
  }

  /// `S1 -> .reading -> S1` 復帰時に `syncCommitTrees()` で左列の `activeDisplay` と `trackedOids` が復元される。
  func testReadingRoundTripToSamePullRequestRestoresCommitTreeActiveDisplay() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "a.txt", content: "v1\n", message: "first")
    gitHub.base = base
    gitHub.head = c1
    gitHub.files = ["a.txt"]
    gitHub.commits = [.init(oid: c1, headline: "first")]

    let hosted = host(repo)
    let state = try XCTUnwrap(hosted.panel.state)
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.commitTree.activeDisplay == .list(oid: c1)
          && hosted.pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: コミット c1 がアクティブ")

    gitHub.holdsLookups = true
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat-other"]).isSuccess)
    pumpMain(
      until: { if case .reading = hosted.panel.pullRequest.answer { true } else { false } },
      "前提: .reading に入る")
    XCTAssertNil(hosted.panel.commitTree.activeDisplay)

    gitHub.holdsLookups = false
    gitHub.release()
    pumpMain(
      until: {
        hosted.panel.state === state && hosted.panel.commitTree.activeDisplay == .list(oid: c1)
      }, "同じ PR 復帰後に activeDisplay が復元される")
    XCTAssertEqual(hosted.panel.tab, .commits)
    XCTAssertTrue(hosted.panel.commitTree.trackedOids.contains(c1))
  }

  /// force-push で表示中コミットが PR 一覧から消えると、`.pullRequestCommit` を閉じて新しい先頭コミットを開き直し、
  /// コミットが 0 件になれば空表示へ移る。
  func testForcePushRemovingShownCommitSwitchesToNewFirstOrShowsEmpty() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let oldOid = try commitFile(repo, path: "old.txt", content: "old\n", message: "old")

    gitHub.base = base
    gitHub.head = oldOid
    gitHub.files = ["old.txt"]
    gitHub.commits = [.init(oid: oldOid, headline: "old")]

    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        editor.commitOid(in: .pullRequestCommit) == oldOid
          && hosted.pane.diffList?.files.map(\.path) == ["old.txt"]
      }, "前提: oldOid が開いている")
    let prList = try XCTUnwrap(editor.heldDiffList(in: .pullRequest)?.list)

    try repo.write("new.txt", "new\n")
    XCTAssertTrue(repo.git(["add", "new.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "--amend", "-qm", "rewritten"]).isSuccess)
    let newOid = repo.head()
    gitHub.head = newOid
    gitHub.files = ["old.txt", "new.txt"]
    gitHub.commits = [.init(oid: newOid, headline: "rewritten")]
    hosted.panel.state?.reload()

    pumpMain(
      until: {
        editor.commitOid(in: .pullRequestCommit) == newOid
          && hosted.pane.diffList?.files.map(\.path) == ["new.txt", "old.txt"]
      }, "消えた oldOid を閉じて新先頭 newOid が自動展開・表示される")
    XCTAssertTrue(editor.heldDiffList(in: .pullRequest)?.list === prList)

    gitHub.commits = []
    hosted.panel.state?.reload()
    pumpMain(
      until: {
        hosted.panel.commitTree.commits.isEmpty && hosted.pane.diffList == nil
          && !hosted.pane.pullRequestNoticeHost.isHidden
      }, "0 コミット化でコミット表示が閉じて案内が出る")
    XCTAssertEqual(hosted.panel.listState, .none)
  }

  /// 未 fetch コミットが `bounds` の新 `.ready` 遷移で自動回復し、同一 `(state, ends)` の確認済み変更では重複再走せず、
  /// PR 上バー再読込（`panel.refresh()`）と概要の「再読込」ボタンでも再読込を起動する。
  func testUnavailableCommitRecoversOnBoundsReadyAndManualReloads() throws {
    let clone = try makeUnfetchedLocalClone()
    let (c1, c2) = (clone.oids[0], clone.oids[1])
    gitHub.base = clone.base
    gitHub.head = clone.base
    gitHub.files = ["one.txt", "two.txt"]
    gitHub.commits = [.init(oid: c1, headline: "first"), .init(oid: c2, headline: "second")]

    let hosted = host(root: clone.path)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    let tree = hosted.panel.commitTree
    pumpMain(until: { state.diffEnds != nil }, "前提: 初期 bounds が ready")

    hosted.panel.onSelectTab(.commits)
    tree.expand(c2)
    pumpMain(
      until: {
        pane.commitDetails.entries[c1] == .failed(.commitMissing)
          && pane.commitDetails.entries[c2] == .failed(.commitMissing)
      }, "c1・c2 が未 fetch 失敗で確定")
    let c1Zone = try XCTUnwrap(pane.diffList?.lead as? CommitOverviewZone)
    XCTAssertTrue(overviewControls(in: c1Zone.picture(width: 900)).contains(.reload))

    // resolveBounds が origin から fetch して新 (state, ends) で .ready へ遷移すると未完了コミットが自動回復する。
    gitHub.head = c2
    state.reload()
    pumpMain(
      until: {
        pane.commitDetails.detail(oid: c1)?.files.map(\.path) == ["one.txt"]
          && pane.commitDetails.detail(oid: c2)?.files.map(\.path) == ["two.txt"]
      }, "bounds の新 .ready 遷移で未完了コミットが自動回復する")
    XCTAssertEqual(pane.diffList?.files.map(\.path), ["one.txt"])

    // 同一 (state, ends) での確認済みトグルでは再読込を再走しない。
    let missingOid = String(repeating: "d", count: 40)
    gitHub.commits.append(.init(oid: missingOid, headline: "missing"))
    state.reload()
    pumpMain(until: { tree.commits.contains(where: { $0.oid == missingOid }) }, "missing 追加")
    tree.expand(missingOid)
    pumpMain(
      until: { pane.commitDetails.entries[missingOid] == .failed(.commitMissing) }, "missing 失敗確定")
    let versionBeforeViewed = pane.commitDetails.version
    state.setViewed(true, paths: ["one.txt"])
    nextTurn()
    XCTAssertEqual(pane.commitDetails.version, versionBeforeViewed, "確認済み変更では重複再読込しない")

    // PR 上バー再読込（panel.refresh()）と概要の「再読込」ボタンの双方で再読込が起動する。
    let versionBeforeRefresh = pane.commitDetails.version
    hosted.panel.refresh()
    pumpMain(until: { pane.commitDetails.version > versionBeforeRefresh }, "panel.refresh() で再読込")
    let missingRow = try XCTUnwrap(tree.layout.index[.commit(oid: missingOid)])
    tree.click(missingRow, in: tree.layout)
    pumpMain(
      until: { pane.commitDetails.entries[missingOid] == .failed(.commitMissing) }, "missing 失敗確定")
    let missingZone = try XCTUnwrap(pane.diffList?.lead as? CommitOverviewZone)
    let versionBeforeButton = pane.commitDetails.version
    missingZone.zone(.pressed(CommitOverviewControl.reload))
    XCTAssertGreaterThan(pane.commitDetails.version, versionBeforeButton, "概要「再読込」ボタンで再読込")
  }

  /// `pressWillArrive(_:)` が `pullRequestCommitList` 外の押下で待っていた間引きの開きを破棄する。
  func testOutsidePressDropsPendingNavigationInPullRequestCommitList() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "a.txt", content: "1\n", message: "c1")
    let c2 = try commitFile(repo, path: "b.txt", content: "2\n", message: "c2")

    gitHub.base = base
    gitHub.head = c2
    gitHub.files = ["a.txt", "b.txt"]
    gitHub.commits = [.init(oid: c1, headline: "c1"), .init(oid: c2, headline: "c2")]

    let hosted = host(repo)
    let pane = hosted.pane
    let tree = hosted.panel.commitTree
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits && hosted.commitList.window != nil
          && pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: c1 が開く")

    var fireWindow: (() -> Void)?
    tree.navigation.delay.schedule = { _, fire in fireWindow = fire }
    let source = pane.pullRequestCommitList.list.source
    source.perform(RowListKey(action: .down, isRepeat: true), in: tree.layout)
    XCTAssertEqual(tree.selection, .commit(oid: c2))
    XCTAssertEqual(hosted.tab.group.editor.commitOid(in: .pullRequestCommit), c1)

    let outsidePoint = NSPoint(x: pane.bounds.width - 40, y: pane.bounds.height / 2)
    let press = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: outsidePoint, modifierFlags: [], timestamp: 0,
        windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
    pane.pressWillArrive(press)
    source.keyDidRelease()
    fireWindow?()
    XCTAssertEqual(hosted.tab.group.editor.commitOid(in: .pullRequestCommit), c1)
  }

  private struct UnfetchedClone {
    let path: String
    let base: String
    let oids: [String]
  }

  private func makeUnfetchedLocalClone() throws -> UnfetchedClone {
    let origin = try TempGitRepo()
    let bare = origin.addOrigin()
    let baseOid = origin.head()
    XCTAssertTrue(origin.git(["push", "-q", "origin", "main"]).isSuccess)
    XCTAssertTrue(origin.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(origin, path: "one.txt", content: "1\n", message: "first")
    let c2 = try commitFile(origin, path: "two.txt", content: "2\n", message: "second")
    XCTAssertTrue(origin.git(["push", "-q", "origin", "feat"]).isSuccess)

    let localDir = TestScratch.caseDir.appendingPathComponent("pr-unfetched-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--single-branch", "--branch", "main", "file://" + bare, localDir.path],
        cwd: origin.dir.path
      ).isSuccess)
    XCTAssertTrue(
      GitRunner.shared.runSync(["switch", "-q", "-c", "feat"], cwd: localDir.path).isSuccess)
    return UnfetchedClone(path: localDir.path, base: baseOid, oids: [c1, c2])
  }
}
