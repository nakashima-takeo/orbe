import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のタブ切替時の焦点退避・`willChangeTab()` の状態および間引き破棄・列外押下による間引き破棄。
extension PullRequestCommitsPaneTests {
  private struct TwoCommitHosted {
    let hosted: Hosted
    let c1: String
    let c2: String
  }

  /// 変更ファイル列・絞り込み欄・コミット列のいずれに焦点がある状態でも、両方向のタブ切替で焦点が窓へ落ちず本文へ退避される。
  func testTabSwitchInBothDirectionsReclaimsSidebarFocus() throws {
    let setup = try hostTwoCommitPullRequest()
    let hosted = setup.hosted
    let pane = hosted.pane
    pumpMain(until: { hosted.filesList.window != nil }, "前提: 変更ファイル列が窓に載る")

    hosted.window.makeFirstResponder(hosted.filesList)
    pumpMain(until: { hosted.panel.isFilesListFocused }, "前提: 変更ファイル列に焦点")
    pane.selectPullRequestTab(.commits)
    pumpMain(until: { hosted.commitList.window != nil }, "コミット列へ切替")
    XCTAssertFalse(hosted.panel.isFilesListFocused)
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "変更ファイル列からの切替で本文へ退避")

    hosted.window.makeFirstResponder(hosted.commitList)
    pumpMain(until: { hosted.panel.commitTree.isFocused }, "前提: コミット列に焦点")
    pane.selectPullRequestTab(.files)
    pumpMain(until: { hosted.filesList.window != nil }, "変更ファイル列へ戻る")
    XCTAssertFalse(hosted.panel.commitTree.isFocused)
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "コミット列からの切替で本文へ退避")

    let filterField = try prFilterField(in: pane.sideHost)
    hosted.window.makeFirstResponder(filterField)
    pumpMain(until: { hosted.panel.isFilterFocused }, "前提: 絞り込み欄に焦点")
    pane.selectPullRequestTab(.commits)
    pumpMain(until: { hosted.commitList.window != nil }, "絞り込み欄からコミット列へ切替")
    XCTAssertFalse(hosted.panel.isFilterFocused)
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "絞り込み欄からの切替で本文へ退避")
  }

  /// 焦点が既に本文にあり `reclaimSidebarFocus()` が列の焦点を外さない前提でも、両方向のタブ切替で `willChangeTab()` が
  /// 未適用フォーカス要求・絞り込み焦点フラグ・保留中の間引き開きを一括破棄する。
  func testTabSwitchInBothDirectionsClearsPendingFocusAndThrottleWithoutReclaim() throws {
    let setup = try hostTwoCommitPullRequest()
    let (hosted, c1, c2) = (setup.hosted, setup.c1, setup.c2)
    let pane = hosted.pane
    let editor = hosted.tab.group.editor
    let panel = hosted.panel
    pumpMain(until: { pane.diffList?.files.count == 2 }, "前提: PR 概要一覧が出る")

    // 変更ファイル側: 本文焦点（focusIsInPullRequest == false）で陽性対照を確認してからタブ切替破棄を見る。
    hosted.window.makeFirstResponder(pane.focusTarget)
    XCTAssertFalse(pane.focusIsInPullRequest, "前提: reclaimSidebarFocus 頼みでない")
    XCTAssertNil(pane.heldListFocus, "前提: フォーカス預かり無し")
    var fireFiles: (() -> Void)?
    panel.navigation.delay.schedule = { _, fire in fireFiles = fire }
    let filesSource = pane.pullRequestList.list.source
    panel.select(.file("a.txt"))
    filesSource.perform(RowListKey(action: .down, isRepeat: true), in: panel.layout)
    filesSource.keyDidRelease()
    fireFiles?()
    XCTAssertEqual(editor.diff(in: .pullRequest)?.id.path, "b.txt", "対: タブを替えなければ遅延開きが発火する")

    panel.select(.overview)
    panel.openSelection(.browse)
    panel.select(.file("a.txt"))
    filesSource.perform(RowListKey(action: .down, isRepeat: true), in: panel.layout)
    filesSource.keyDidRelease()
    panel.requestFocus()
    panel.isFilterFocused = true
    XCTAssertTrue(panel.filesFocusRequest && !pane.focusIsInPullRequest)

    pane.selectPullRequestTab(.commits)
    XCTAssertFalse(panel.filesFocusRequest, "willChangeTab が未適用フォーカス要求を消す")
    XCTAssertFalse(panel.isFilterFocused, "willChangeTab が絞り込み焦点フラグを消す")
    fireFiles?()
    XCTAssertNil(editor.diff(in: .pullRequest), "隠れた変更ファイルタブの遅延開きが暴発しない")

    // コミット側: 本文焦点（focusIsInPullRequest == false）で陽性対照→タブ切替破棄を確認する。
    pumpMain(
      until: { editor.commitOid(in: .pullRequestCommit) == c1 && pane.diffList?.files.count == 1 },
      "前提: コミット c1 が開く")
    panel.commitTree.collapse(c1)
    hosted.window.makeFirstResponder(pane.focusTarget)
    XCTAssertFalse(pane.focusIsInPullRequest, "前提: reclaimSidebarFocus 頼みでない")
    var fireCommit: (() -> Void)?
    panel.commitTree.navigation.delay.schedule = { _, fire in fireCommit = fire }
    let commitSource = pane.pullRequestCommitList.list.source
    commitSource.perform(RowListKey(action: .down, isRepeat: true), in: panel.commitTree.layout)
    commitSource.keyDidRelease()
    fireCommit?()
    XCTAssertEqual(editor.commitOid(in: .pullRequestCommit), c2, "対: タブを替えなければ遅延開きが発火する")

    commitSource.perform(RowListKey(action: .up, isRepeat: true), in: panel.commitTree.layout)
    commitSource.keyDidRelease()
    panel.requestFocus()
    XCTAssertTrue(panel.commitTree.wantsFocus && !pane.focusIsInPullRequest)

    pane.selectPullRequestTab(.files)
    XCTAssertFalse(panel.commitTree.wantsFocus, "willChangeTab がコミット列の未適用フォーカス要求を消す")
    fireCommit?()
    XCTAssertEqual(editor.commitOid(in: .pullRequestCommit), c2, "隠れたコミットタブの遅延開きが暴発しない")
  }

  /// コミット列で `↓` 長押し中（および離した直後）に列外の左列境ハンドルを押すと、
  /// 焦点が列に残る押下であっても `pressWillArrive(_:)` が待っていた間引きの開きを破棄する。
  func testOutsidePressDropsPendingNavigationInPullRequestCommitList() throws {
    let setup = try hostTwoCommitPullRequest()
    let (hosted, c1, c2) = (setup.hosted, setup.c1, setup.c2)
    let pane = hosted.pane
    let editor = hosted.tab.group.editor
    let tree = hosted.panel.commitTree
    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits && hosted.commitList.window != nil
          && pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: c1 が開く")
    tree.collapse(c1)

    // 陽性対照: 列外押下が無ければ、離上して間引き窓が閉じた時点で c2 が開く。
    let closePositive = holdPrCommitArrow(hosted, released: true, targetOid: c2, up: false)
    closePositive()
    XCTAssertEqual(
      editor.commitOid(in: .pullRequestCommit), c2,
      "対: 列外押下が無ければ離上＋窓閉じで開く（これが成り立たなくなれば下の破棄確認の時点も成り立たない）")

    // 陰性検証: 焦点が列に残る左列境ハンドルを押すと、押しっぱなし・離上直後の双方で遅延開きを捨てる。
    placeOffscreen(hosted.window)
    for released in [false, true] {
      tree.select(.commit(oid: c2))
      let closeWindow = holdPrCommitArrow(hosted, released: released, targetOid: c1, up: true)
      let handle = pane.sidebarHandle
      XCTAssertFalse(handle.isHidden, "前提: 左列の境のハンドルが見えている")
      try click(handle, at: NSPoint(x: handle.bounds.midX, y: handle.bounds.midY))
      XCTAssertTrue(
        tree.isFocused,
        "前提: 押下後も焦点はコミット列に残る（focusDidChange ではなく pressWillArrive で間引きを捨てる）")

      closeWindow()
      tree.navigation.keyDidRelease()
      closeWindow()
      XCTAssertEqual(
        editor.commitOid(in: .pullRequestCommit), c2,
        released ? "離上直後の列外押下で遅延開きを捨てる" : "押しっぱなしの列外押下で遅延開きを捨てる")
    }
  }

  private func hostTwoCommitPullRequest() throws -> TwoCommitHosted {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let c1 = try commitFile(repo, path: "a.txt", content: "1\n", message: "c1")
    let c2 = try commitFile(repo, path: "b.txt", content: "2\n", message: "c2")
    gitHub.base = base
    gitHub.head = c2
    gitHub.files = ["a.txt", "b.txt"]
    gitHub.commits = [.init(oid: c1, headline: "c1"), .init(oid: c2, headline: "c2")]
    return TwoCommitHosted(hosted: host(repo), c1: c1, c2: c2)
  }

  private func holdPrCommitArrow(
    _ hosted: Hosted, released: Bool, targetOid: String, up: Bool
  ) -> () -> Void {
    let list = hosted.pane.pullRequestCommitList.list
    let tree = hosted.panel.commitTree
    hosted.window.makeFirstResponder(list)
    pumpMain(
      until: { tree.isFocused && list.rowCount == tree.layout.items.count },
      "前提: コミット列に焦点があり、列の行が今の組に揃う")
    XCTAssertNotEqual(tree.selection, .commit(oid: targetOid), "前提: キーで選択が動く")
    var fireWindow: (() -> Void)?
    tree.navigation.delay.schedule = { _, fire in fireWindow = fire }
    let key = String(
      UnicodeScalar((up ? NSEvent.SpecialKey.upArrow : NSEvent.SpecialKey.downArrow).rawValue)!)
    list.keyDown(with: .key(key, [], isRepeat: true))
    XCTAssertEqual(tree.selection, .commit(oid: targetOid))
    if released {
      list.keyUp(with: .keyRelease(key))
      XCTAssertNotNil(fireWindow, "前提: 離した時点で遅延開きの窓が予約されている")
    }
    hosted.pane.layoutSubtreeIfNeeded()
    return { fireWindow?() }
  }

  private func prFilterField(in view: NSView) throws -> NSView {
    func find(in current: NSView) -> [NSView] {
      (current is EditorTextField.Field ? [current] : []) + current.subviews.flatMap(find(in:))
    }
    return try XCTUnwrap(find(in: view).first, "前提: PR 絞り込み欄が存在する")
  }
}
