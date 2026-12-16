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

  /// `pullRequestState` は両スロットの個別・保持一覧から PR 状態を引き、`resetDiffs(on:)` は全スロット閉鎖と
  /// `.primary` 復帰を 1 回の通知で完了し、変化が無ければ通知せず `false` を返す。
  func testPullRequestStateAndAtomicResetDiffs() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(
      surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .pullRequest)
    defer { session.releaseDiffs() }
    let oid = repo.head()

    let prKey = PullRequestState.Key(
      commonDir: TestScratch.caseDir.appendingPathComponent("pr-reset-\(UUID().uuidString)").path,
      id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: 12)))
    let prState = PullRequestState.shared(for: prKey, source: PullRequestFakeGitHub().source)
    let prFileKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .pullRequest(prState))
    let prCommit = EditorDiff.CommitDiff(
      oid: oid, parent: nil, originalPath: nil, origin: .pullRequest(prState))
    let prCommitKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(prCommit))
    let changeKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)

    // 初期状態（全スロット空かつ .primary）での resetDiffs は変化なし（通知 0 回・false）。
    var notifications = 0
    session.onChange = { notifications += 1 }
    XCTAssertNil(session.pullRequestState)
    XCTAssertFalse(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 0)
    XCTAssertFalse(session.resetDiffs(on: .files))
    XCTAssertEqual(notifications, 0)

    // Changes スロットも開いた上で、PR の両スロットと .commits モードを用意する。
    _ = try session.showDiffList(.allChanges, files: [changeKey], lead: nil)
    _ = try session.showDiffList(.pullRequestOverview(prState), files: [prFileKey], lead: nil)
    _ = try session.showDiffList(
      .commit(oid: oid, origin: .pullRequest(prState)), files: [prCommitKey], lead: nil)
    _ = try session.openDiff(
      prCommitKey, returnTo: .dynamic(keeping: .commit(oid: oid, origin: .pullRequest(prState))))
    XCTAssertTrue(session.pullRequestState === prState)
    XCTAssertEqual(session.diffMode(on: .pullRequest), .commits)

    // 両スロット閉鎖と .primary 復帰が 1 回の onChange で原子的に完了し、Changes スロットは残る。
    notifications = 0
    var observedDuringChange: (mode: DiffMode, state: PullRequestState?)?
    session.onChange = {
      notifications += 1
      observedDuringChange = (session.diffMode(on: .pullRequest), session.pullRequestState)
    }
    XCTAssertTrue(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(observedDuringChange?.mode, .primary)
    XCTAssertNil(observedDuringChange?.state)
    XCTAssertNil(session.diffList(in: .pullRequest))
    XCTAssertNil(session.diffList(in: .pullRequestCommit))
    XCTAssertEqual(session.diffMode(on: .pullRequest), .primary)
    XCTAssertNotNil(session.heldDiffList(in: .changes))

    // 連続呼び出しは無操作で通知しない。
    XCTAssertFalse(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 1)

    // スロットが空でも .commits モードに居れば resetDiffs が .primary へ戻して true を返す。
    session.selectDiffMode(.commits, on: .pullRequest)
    notifications = 0
    XCTAssertTrue(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(session.diffMode(on: .pullRequest), .primary)

    // .pullRequestCommit スロットの保持一覧だけでも、個別だけでも pullRequestState が引ける。
    _ = try session.showDiffList(
      .commit(oid: oid, origin: .pullRequest(prState)), files: [prCommitKey], lead: nil)
    XCTAssertTrue(session.pullRequestState === prState)
    _ = try session.openDiff(prCommitKey, returnTo: .dynamic(keeping: nil))
    XCTAssertNil(session.heldDiffList(in: .pullRequestCommit))
    XCTAssertTrue(session.pullRequestState === prState)
  }
}

extension EditorSessionSlotTests {
  /// 一覧の見出しパスから入った個別の固定の戻り先（`.fixed`）は `.changes` スロットだけが覚え、グラフタブへ切り替えても
  /// 変更タブ側に残り、表示モードを変えない裏の追従でも引き継がれる。ほかの 3 スロットでは覚えない。
  func testPinnedReturnListStaysInChangesSlot() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let oid = repo.head()
    let prKey = PullRequestState.Key(
      commonDir: TestScratch.caseDir.appendingPathComponent("pr-pin-\(UUID().uuidString)").path,
      id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: 9)))
    let prState = PullRequestState.shared(for: prKey, source: PullRequestFakeGitHub().source)

    let workingKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let stagedKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged)
    let changesCommit = DiffListID.commit(oid: oid, origin: .changes)
    let commitKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)))
    let prFileKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .pullRequest(prState))
    let prCommit = DiffListID.commit(oid: oid, origin: .pullRequest(prState))
    let prCommitKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: oid, parent: nil, originalPath: nil, origin: .pullRequest(prState))))

    _ = try session.showDiffList(.allChanges, files: [workingKey], lead: nil)
    _ = try session.openDiff(workingKey, returnTo: .fixed(.allChanges))
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)
    XCTAssertEqual(session.pinnedReturnList(on: .changes), .allChanges)

    // グラフタブへ切り替えると画面の戻り先はグラフ側（無し）になり、変更タブ側の戻り先は残る。
    _ = try session.showDiffList(changesCommit, files: [commitKey], lead: nil)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertNil(session.pinnedReturnList(on: .changes))
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)

    // 表示モードを変えない裏の追従は、固定の戻り先を引き継ぐ。
    let followed = session.pinnedReturnList(in: .changes).map(EditorSession.DiffReturn.fixed)
    _ = try session.openDiff(
      stagedKey, returnTo: try XCTUnwrap(followed), activatesMode: false)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertEqual(session.diff(in: .changes)?.id, stagedKey)
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)

    // ほかの 3 スロットは `.fixed` で開いても覚えない。
    _ = try session.openDiff(commitKey, returnTo: .fixed(changesCommit))
    _ = try session.showDiffList(.pullRequestOverview(prState), files: [prFileKey], lead: nil)
    _ = try session.openDiff(prFileKey, returnTo: .fixed(.pullRequestOverview(prState)))
    _ = try session.showDiffList(prCommit, files: [prCommitKey], lead: nil)
    _ = try session.openDiff(prCommitKey, returnTo: .fixed(prCommit))
    for slot in DiffSlot.allCases where slot != .changes {
      XCTAssertNil(session.pinnedReturnList(in: slot), "\(slot) は固定の戻り先を覚えない")
    }
  }

  /// 同じキーで `.fixed` と `.dynamic` を行き来すると通知し、一覧を出す・スロットを閉じる・画面を戻すと固定の戻り先が外れる。
  func testPinnedReturnListNotifiesOnChangeAndClears() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let workingKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let stagedKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged)
    _ = try session.showDiffList(.allChanges, files: [workingKey], lead: nil)

    // 同じキーで `.fixed` と `.dynamic` を行き来すると、そのたびに 1 回通知する（変わらなければ通知しない）。
    _ = try session.openDiff(stagedKey, returnTo: .fixed(.allChanges))
    var notifications = 0
    session.onChange = { notifications += 1 }
    _ = try session.openDiff(stagedKey, returnTo: .dynamic(keeping: .allChanges))
    XCTAssertNil(session.pinnedReturnList(in: .changes))
    XCTAssertEqual(notifications, 1)
    _ = try session.openDiff(stagedKey, returnTo: .fixed(.allChanges))
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)
    XCTAssertEqual(notifications, 2)
    _ = try session.openDiff(stagedKey, returnTo: .fixed(.allChanges))
    XCTAssertEqual(notifications, 2, "戻り先が変わらなければ通知しない")

    // 一覧を出す・スロットを閉じる・画面を戻すと外れる。
    _ = try session.showDiffList(.allChanges, files: [workingKey], lead: nil)
    XCTAssertNil(session.pinnedReturnList(in: .changes), "一覧を出すと外れる")
    _ = try session.openDiff(stagedKey, returnTo: .fixed(.allChanges))
    session.closeDiff(in: .changes)
    XCTAssertNil(session.pinnedReturnList(in: .changes), "スロットを閉じると外れる")
    _ = try session.showDiffList(.allChanges, files: [workingKey], lead: nil)
    _ = try session.openDiff(stagedKey, returnTo: .fixed(.allChanges))
    XCTAssertTrue(session.resetDiffs(on: .changes))
    XCTAssertNil(session.pinnedReturnList(in: .changes), "画面を戻すと外れる")
  }
}
