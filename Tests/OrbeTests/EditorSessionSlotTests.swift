import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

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

    session.selectDiffMode(.primary, on: .changes)
    XCTAssertTrue(session.diffList(on: .changes) === changesList)
    XCTAssertTrue(session.heldDiffList(in: .changesCommit)?.list === commitList)

    session.selectDiffMode(.commits, on: .changes)
    XCTAssertTrue(session.diffList(on: .changes) === commitList)
    XCTAssertTrue(session.heldDiffList(in: .changes)?.list === changesList)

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

    _ = try session.openDiff(stagedKey, activatesMode: false)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertEqual(session.diff(in: .changes)?.id, stagedKey)

    var changes = 0
    session.onChange = { changes += 1 }
    _ = try session.openDiff(stagedKey, activatesMode: true)
    XCTAssertEqual(session.diffMode(on: .changes), .primary)
    XCTAssertEqual(changes, 1)

    session.closeDiff(in: .changes)
    XCTAssertNil(session.diffList(in: .changes))
    XCTAssertEqual(session.commitOid(in: .changesCommit), oid)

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

    session.selectDiffMode(.primary, on: .pullRequest)
    XCTAssertTrue(session.diffList(on: .pullRequest) === prOverview)
    XCTAssertTrue(session.heldDiffList(in: .pullRequestCommit)?.list === prCommitList)

    session.selectDiffMode(.commits, on: .pullRequest)
    let prSingle = try session.openDiff(
      prCommitKey, returnTo: .dynamic(keeping: .commit(oid: oid, origin: .pullRequest(prState))))
    XCTAssertEqual(prSingle.id, prCommitKey)
    XCTAssertTrue(session.heldDiffList(in: .pullRequest)?.list === prOverview)
    XCTAssertTrue(session.heldDiffList(in: .pullRequestCommit)?.list === prCommitList)

    session.closeDiff(on: .pullRequest)
    XCTAssertNil(session.diffList(in: .pullRequest))
    XCTAssertNil(session.diffList(in: .pullRequestCommit))
    XCTAssertNotNil(session.heldDiffList(in: .changes))
    XCTAssertNotNil(session.heldDiffList(in: .changesCommit))
  }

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

    var notifications = 0
    session.onChange = { notifications += 1 }
    XCTAssertNil(session.pullRequestState)
    XCTAssertFalse(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 0)
    XCTAssertFalse(session.resetDiffs(on: .files))
    XCTAssertEqual(notifications, 0)

    _ = try session.showDiffList(.allChanges, files: [changeKey], lead: nil)
    _ = try session.showDiffList(.pullRequestOverview(prState), files: [prFileKey], lead: nil)
    _ = try session.showDiffList(
      .commit(oid: oid, origin: .pullRequest(prState)), files: [prCommitKey], lead: nil)
    _ = try session.openDiff(
      prCommitKey, returnTo: .dynamic(keeping: .commit(oid: oid, origin: .pullRequest(prState))))
    XCTAssertTrue(session.pullRequestState === prState)
    XCTAssertEqual(session.diffMode(on: .pullRequest), .commits)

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

    XCTAssertFalse(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 1)

    session.selectDiffMode(.commits, on: .pullRequest)
    notifications = 0
    XCTAssertTrue(session.resetDiffs(on: .pullRequest))
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(session.diffMode(on: .pullRequest), .primary)

    _ = try session.showDiffList(
      .commit(oid: oid, origin: .pullRequest(prState)), files: [prCommitKey], lead: nil)
    XCTAssertTrue(session.pullRequestState === prState)
    _ = try session.openDiff(prCommitKey, returnTo: .dynamic(keeping: nil))
    XCTAssertNil(session.heldDiffList(in: .pullRequestCommit))
    XCTAssertTrue(session.pullRequestState === prState)
  }
}

extension EditorSessionSlotTests {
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

    _ = try session.showDiffList(changesCommit, files: [commitKey], lead: nil)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertNil(session.pinnedReturnList(on: .changes))
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)

    let followed = session.pinnedReturnList(in: .changes).map(EditorSession.DiffReturn.fixed)
    _ = try session.openDiff(
      stagedKey, returnTo: try XCTUnwrap(followed), activatesMode: false)
    XCTAssertEqual(session.diffMode(on: .changes), .commits)
    XCTAssertEqual(session.diff(in: .changes)?.id, stagedKey)
    XCTAssertEqual(session.pinnedReturnList(in: .changes), .allChanges)

    _ = try session.openDiff(commitKey, returnTo: .fixed(changesCommit))
    _ = try session.showDiffList(.pullRequestOverview(prState), files: [prFileKey], lead: nil)
    _ = try session.openDiff(prFileKey, returnTo: .fixed(.pullRequestOverview(prState)))
    _ = try session.showDiffList(prCommit, files: [prCommitKey], lead: nil)
    _ = try session.openDiff(prCommitKey, returnTo: .fixed(prCommit))
    for slot in DiffSlot.allCases where slot != .changes {
      XCTAssertNil(session.pinnedReturnList(in: slot), "\(slot) は固定の戻り先を覚えない")
    }
  }

  func testPinnedReturnListNotifiesOnChangeAndClears() throws {
    let repo = try TempGitRepo()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .changes)
    defer { session.releaseDiffs() }
    let workingKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    let stagedKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged)
    _ = try session.showDiffList(.allChanges, files: [workingKey], lead: nil)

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
