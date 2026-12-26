import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteTests {
  private func pendingCreate(_ name: String) -> (
    WorktreePaletteModel, () -> [WorktreeDestination]
  ) {
    let p = makeCreatableModel(remoteBranchesLanded: false)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type(name, into: p)
    p.activate()
    XCTAssertTrue(p.hasPendingActivation, "前提: ↵ は預かられる")
    return (p, { executed })
  }

  private func land(
    _ p: WorktreePaletteModel, remotes: [String], locals: [String] = []
  ) {
    p.setSource(
      creatableSource { input in
        input.remoteBranches.insert(
          contentsOf: remotes.map {
            GitRemoteBranch(remote: "origin", branch: $0, relativeDate: "now")
          },
          at: 0)
        input.localBranches.insert(
          contentsOf: locals.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
          at: 0)
      })
  }

  func testHeldEnterCreatesWhenTheCreateRowSurvivesAPartialRemoteMatch() {
    let (p, executed) = pendingCreate("topic")

    land(p, remotes: ["feature/topic-x"])

    XCTAssertEqual(executed(), [.newBranch(name: "topic", base: .ref("origin/release/0.8"))])
    XCTAssertFalse(p.hasPendingActivation)
  }

  func testHeldEnterDoesNothingWhenOnlyAPartialRemoteMatchRemains() {
    let (p, executed) = pendingCreate("topic")

    land(p, remotes: ["feature/topic-x"], locals: ["topic/old"])

    XCTAssertEqual(executed(), [])
    XCTAssertFalse(p.hasPendingActivation, "預かりは解く")
  }

  func testHeldEnterOpensTheSameNamedRemoteOverANewerPartialMatch() {
    let (p, executed) = pendingCreate("topic")

    land(p, remotes: ["feature/topic-x", "topic"])

    XCTAssertEqual(
      executed(),
      [.remoteBranch(GitRemoteBranchRef(remote: "origin", branch: "topic"), existingWorktree: nil)])
  }

  func testHeldEnterOnACreateRowChosenWithArrowsOpensTheSameNamedRemote() {
    let p = makeCreatableModel(remoteBranchesLanded: false)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("caret", into: p)
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret", "前提: 一致する既存の行が選ばれる")
    p.move(-1)
    XCTAssertEqual(p.selectedItem?.action, .createBranch(name: "caret"), "前提: 作成行へ動かした")
    p.activate()
    XCTAssertTrue(p.hasPendingActivation)

    land(p, remotes: ["feature/caret-x", "caret"])

    XCTAssertEqual(
      executed,
      [.remoteBranch(GitRemoteBranchRef(remote: "origin", branch: "caret"), existingWorktree: nil)])
  }

  func testEnterOnANameThatCannotBeCreatedIsNotHeldBeforeTheFetchLands() {
    for (name, valid) in [
      ("bad..name", false), ("-zz", true), ("fix/ime-caret/sub", true), ("pr/214", true),
    ] {
      let p = makeCreatableModel(remoteBranchesLanded: false)
      p.query = name
      p.onQueryChanged()
      if !name.hasPrefix("-") { p.applyBranchNameCheck(name, isValid: valid) }
      XCTAssertTrue(p.items.isEmpty, "前提: \(name) に一致する行も作成行も無い")

      p.activate()

      XCTAssertFalse(p.hasPendingActivation, name)
      XCTAssertFalse(p.isLocked, "\(name): esc と入力が効く")
    }
  }

  func testHeldCreateShowsItIsCheckingRemoteBranchesUntilTheFetchLands() throws {
    let (entered, _) = pendingCreate("topic")
    XCTAssertTrue(entered.isAwaitingRemoteBranches, "↵")

    let p = makeCreatableModel(remoteBranchesLanded: false)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("topic", into: p)
    XCTAssertFalse(p.isAwaitingRemoteBranches, "預ける前は示さない")
    let row = try XCTUnwrap(p.items.firstIndex { $0.action == .createBranch(name: "topic") })
    p.activate(at: row)
    XCTAssertTrue(p.hasPendingActivation, "タップも預かる")
    XCTAssertTrue(p.isAwaitingRemoteBranches, "タップ")

    land(p, remotes: [])

    XCTAssertFalse(p.isAwaitingRemoteBranches)
    XCTAssertEqual(executed, [.newBranch(name: "topic", base: .ref("origin/release/0.8"))])
  }

  func testWaitingOnlyForTheNameAnswerIsNotShownAsCheckingRemoteBranches() {
    let p = makeCreatableModel()
    type("topic", into: p, valid: nil)
    p.activate()

    XCTAssertTrue(p.hasPendingActivation, "前提: 答えを待って預かる")
    XCTAssertFalse(p.isAwaitingRemoteBranches)
  }

  func testHeldEnterOpensSlashedRemoteBranchByLocalBranchName() {
    let (p, executed) = pendingCreate("topic")

    p.setSource(
      creatableSource { input in
        input.remoteBranches.insert(
          contentsOf: [
            GitRemoteBranch(
              remote: "team/upstream", branch: "feature/topic-x", relativeDate: "now"),
            GitRemoteBranch(remote: "team/upstream", branch: "topic", relativeDate: "now"),
          ],
          at: 0)
      })

    XCTAssertEqual(
      executed(),
      [
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "topic"), existingWorktree: nil)
      ])
  }
}
