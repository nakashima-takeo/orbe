import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreeCreateTimeoutTests: OrbeTestCase {
  func testTimedOutWorktreeCreationShowsDedicatedMessage() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("reference-transaction", body: fixture.waitingBody)
    let clock = ManualClock()

    let localization = LocalizationStore(language: .ja)
    let provider = WorktreePaletteDataProvider(
      cwd: fixture.root, model: WorktreePaletteModel(), localization: localization,
      worktreeTemplate: "{parent}/wt-{slug}", runner: GitRunner(clock: clock.waits),
      openLists: .idle())
    provider.load()
    XCTAssertTrue(
      waitUntil(10) { provider.facts.repo != nil }, "前提: リポジトリを解決できていること")

    var resolution: WorktreeRepoFacts.DirectoryResolution?
    var done = false
    provider.facts.prepareDirectory(for: .newBranch(name: "issue/44", base: .defaultBranch)) {
      if case .resolved(let resolved) = $0 { resolution = resolved }
      done = true
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: worktree の作成が hook で止まっている")
    fixture.expireIdleLimit(on: clock, until: { done })

    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: fixture.dir.appendingPathComponent("wt-issue-44/.git").path),
      "前提: 実体が出来る前に止まっている（出来ていれば成功読み替えに吸われ、文言経路を測れない）")
    guard case .failed(let message) = try XCTUnwrap(resolution) else {
      return XCTFail("打ち切られた作成は失敗として返る")
    }
    XCTAssertEqual(
      message, localization.string(.gitTimedOut),
      "git は何も言い残さないので、モデル層が専用文言を当てる")
  }

  func testADeviceUsesTheWorktreeWhoseHookWasStopped() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    let clock = ManualClock()
    let facts = WorktreeRepoFacts(
      cwd: fixture.root, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "{parent}/wt-{slug}", runner: GitRunner(clock: clock.waits),
      purpose: .startForDevice(WorktreeDeviceCreation(requestId: UUID()) { _ in false }))
    facts.load()
    pumpMain(until: { facts.hasLandedGit }, timeout: 20, "前提: リポジトリを読み込み終えている")

    var resolution: WorktreeRepoFacts.DirectoryResolution?
    facts.prepareLatestDirectory(for: .newBranch(name: "made", base: .defaultBranch)) {
      resolution = $0
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: worktree ができた後に、フックで止まっている")
    fixture.expireIdleLimit(on: clock, until: { resolution != nil })

    guard case .ready(let path) = try XCTUnwrap(resolution) else {
      return XCTFail("できた worktree を使わない: \(String(describing: resolution))")
    }
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .intact)
  }
}
