import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `EditorSession` のタブ別 2 スロット構造（`DiffSlot`・`DiffMode`・`activatesMode`・`closeDiff(in:)`・`commitOid(in:)`）。
///
/// 壊れると何が起きるか。変更タブとグラフタブの往復で一方の保持一覧や個別差分が消える、
/// 変更 0 件時に `.changes` を閉じて `.changesCommit` まで道連れになる、
/// 制御 API `open_diff` でグラフタブから変更タブへ切り替わらない、
/// 裏スロットの追従更新でアクティブなグラフタブが勝手に変更タブへ戻される。
@MainActor
final class EditorSessionSlotTests: OrbeTestCase {
  func testChangesAndCommitSlotsHoldIndependentListsAndSingles() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let oid = repo.head()

    let changeKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let commit = EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)
    let commitKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(commit))

    let changesList = try session.showDiffList(.allChanges, files: [changeKey], lead: nil)
    XCTAssertTrue(changesList.usesActionGutter)
    XCTAssertEqual(session.diffMode(on: .changes), .primary)
    XCTAssertTrue(session.diffList(on: .changes) === changesList)

    let commitList = try session.showDiffList(
      .commit(oid: oid, origin: .changes), files: [commitKey], lead: nil)
    XCTAssertFalse(commitList.usesActionGutter)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertTrue(session.diffList(on: .changes) === commitList)
    XCTAssertEqual(session.commitOid(in: .changesCommit), oid)
    XCTAssertNil(session.commitOid(in: .changes))

    // タブ往復しても双方の保持一覧が生きたまま切り替わる
    session.selectDiffMode(.primary, on: .changes)
    XCTAssertTrue(session.diffList(on: .changes) === changesList)
    XCTAssertTrue(session.heldDiffList(in: .changesCommit)?.list === commitList)

    session.selectDiffMode(.commits, on: .changes)
    XCTAssertTrue(session.diffList(on: .changes) === commitList)
    XCTAssertTrue(session.heldDiffList(in: .changes)?.list === changesList)

    // .changesCommit で個別を開いても .changes の保持一覧は残る
    let commitDiff = try session.openDiff(
      commitKey, returnTo: .dynamic(keeping: .commit(oid: oid, origin: .changes)))
    XCTAssertEqual(commitDiff.id, commitKey)
    XCTAssertEqual(session.commitOid(in: .changesCommit), oid)
    XCTAssertTrue(session.heldDiffList(in: .changesCommit)?.list === commitList)
    XCTAssertTrue(session.heldDiffList(in: .changes)?.list === changesList)
  }

  func testActivatesModeControlsTabSwitchingAndCloseDiffInSlotIsIsolated() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let oid = repo.head()

    let workingKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let stagedKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged)
    let commit = EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)
    let commitKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(commit))

    _ = try session.openDiff(workingKey)
    _ = try session.showDiffList(.commit(oid: oid, origin: .changes), files: [commitKey], lead: nil)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)

    // activatesMode: false は裏スロットだけ更新してアクティブモードを変えない
    _ = try session.openDiff(stagedKey, activatesMode: false)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertEqual(session.diff(in: .changes)?.id, stagedKey)

    // 既に裏スロットに開いている同一キーでも activatesMode: true ならモード切替と通知が走る
    var changes = 0
    session.onChange = { changes += 1 }
    _ = try session.openDiff(stagedKey, activatesMode: true)
    XCTAssertEqual(session.diffMode(on: .changes), .primary)
    XCTAssertEqual(changes, 1)

    // closeDiff(in: .changes) は .changesCommit を壊さない
    session.closeDiff(in: .changes)
    XCTAssertNil(session.diffList(in: .changes))
    XCTAssertEqual(session.commitOid(in: .changesCommit), oid)

    // releaseDiffs() は全スロットを閉じ全画面のモードを .primary へ戻す
    session.selectDiffMode(.commits, on: .changes)
    session.releaseDiffs()
    XCTAssertNil(session.diffList(in: .changesCommit))
    XCTAssertEqual(session.diffMode(on: .changes), .primary)
  }

  func testPullRequestCommitSlotIsIndependentAndCloseDiffOnScreenClearsBothSlots() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let oid = repo.head()

    let prKey = PullRequestState.Key(
      commonDir: TestScratch.caseDir.appendingPathComponent("pr-slot-\(UUID().uuidString)").path,
      id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: 7)))
    let prState = PullRequestState.shared(for: prKey, source: PullRequestFakeGitHub().source)

    let changeKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let changesCommitKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)))
    let prFileKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .pullRequest(prState))
    let prCommit = EditorDiff.CommitDiff(
      oid: oid, parent: nil, originalPath: nil, origin: .pullRequest(prState))
    let prCommitKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(prCommit))

    _ = try session.showDiffList(.allChanges, files: [changeKey], lead: nil)
    _ = try session.showDiffList(
      .commit(oid: oid, origin: .changes), files: [changesCommitKey], lead: nil)
    let prOverview = try session.showDiffList(
      .pullRequestOverview(prState), files: [prFileKey], lead: nil)
    let prCommitList = try session.showDiffList(
      .commit(oid: oid, origin: .pullRequest(prState)), files: [prCommitKey], lead: nil)

    XCTAssertFalse(prCommitList.usesActionGutter)
    XCTAssertEqual(session.diffMode(on: .pullRequest), .commits)
    XCTAssertEqual(session.activeSlot(on: .pullRequest), .pullRequestCommit)
    XCTAssertTrue(session.diffList(on: .pullRequest) === prCommitList)
    XCTAssertEqual(session.commitOid(in: .pullRequestCommit), oid)
    XCTAssertNil(session.commitOid(in: .pullRequest))

    // PR 画面のモード往復で .pullRequest と .pullRequestCommit が独立に維持される
    session.selectDiffMode(.primary, on: .pullRequest)
    XCTAssertTrue(session.diffList(on: .pullRequest) === prOverview)
    XCTAssertTrue(session.heldDiffList(in: .pullRequestCommit)?.list === prCommitList)

    session.selectDiffMode(.commits, on: .pullRequest)
    let prSingle = try session.openDiff(
      prCommitKey, returnTo: .dynamic(keeping: .commit(oid: oid, origin: .pullRequest(prState))))
    XCTAssertEqual(prSingle.id, prCommitKey)
    XCTAssertTrue(session.heldDiffList(in: .pullRequest)?.list === prOverview)
    XCTAssertTrue(session.heldDiffList(in: .pullRequestCommit)?.list === prCommitList)

    // closeDiff(on: .pullRequest) は PR 側の 2 スロットだけを閉じ、Changes 側の 2 スロットは残す
    session.closeDiff(on: .pullRequest)
    XCTAssertNil(session.diffList(in: .pullRequest))
    XCTAssertNil(session.diffList(in: .pullRequestCommit))
    XCTAssertNotNil(session.heldDiffList(in: .changes))
    XCTAssertNotNil(session.heldDiffList(in: .changesCommit))
  }
}
