import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testDraftEffortFollowsTheDefaultUntilSelectedAndIsUsedFromTheFirstTurn() throws {
    let requests = HarnessRequestLog()
    let efforts = HarnessEffortTestCase.bothModels
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      fakeACPCommand() + " --efforts-json '\(efforts)' "
      + requests.launchArguments.map { "'\($0)'" }.joined(separator: " ")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let configStore = wc.harnessRuntime.configStore
    XCTAssertNil(stream.displayedEffort, "モデルが決まるまで effort を出さない")

    body.updateFreshDraft { $0.select(kind: .claude, model: "fake-small") }
    XCTAssertEqual(stream.displayedEffort, .unset)
    try configStore.setDefaultEffort("medium", kind: .claude, model: "fake-small")
    XCTAssertEqual(stream.displayedEffort, .value("medium"))

    wc.harnessRuntime.effortCatalog.recordFetched(
      [
        "fake-small": HarnessEffortCandidates(
          options: HarnessEffortScene.claudeEfforts, recommended: "medium")
      ], for: .claude, startedAt: .now)
    try selectDraftEffort("low", in: wc)
    XCTAssertEqual(stream.displayedEffort, .value("low"))
    try configStore.setDefaultEffort("high", kind: .claude, model: "fake-small")
    XCTAssertEqual(stream.displayedEffort, .value("low"), "選んだ値は既定の変更で変わらない")

    stream.openModelPalette()
    try XCTUnwrap(wc.model.harnessModelPalette).tap("claude/current")
    XCTAssertEqual(stream.displayedEffort, .value("high"), "モデルを選び直すと既定へ戻る")

    try selectDraftEffort("low", in: wc)
    XCTAssertFalse(body.isConnecting, "選択だけでは CLI へ接続しない")
    stream.composer.updateDraftFromUser("!say x")
    stream.submitComposer()
    pumpMain(until: { requests.sent.contains("session/prompt") }, "初回の入力が CLI へ届く")
    XCTAssertEqual(
      requests.sent.filter { $0.hasPrefix("effort=") || $0 == "session/prompt" },
      ["effort=low", "session/prompt"])
  }

  private func selectDraftEffort(_ effort: String, in wc: WindowController) throws {
    wc.showHarnessEffortPalette(for: try XCTUnwrap(wc.current.tabs.last))
    let palette = try XCTUnwrap(wc.model.harnessEffortPalette)
    let row = try XCTUnwrap(palette.content.rows.first { $0.value == effort })
    palette.tap(row.id)
    XCTAssertNil(wc.model.harnessEffortPalette, "確定で閉じる")
  }
}
