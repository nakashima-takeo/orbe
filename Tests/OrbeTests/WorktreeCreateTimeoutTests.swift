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
}
