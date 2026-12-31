import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testApplySettingCustomCommandClearsCoordinatorErrorForTargetKindOnly() throws {
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-err-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let coord = wc.harnessAdapterCoordinator
    var milestones = 0
    coord.onMilestoneChange = { milestones += 1 }
    let seedErrors: ([HarnessAgentKind: HarnessAdapterError]) -> Void = { errors in
      coord.applyPreviewState(errorByKind: errors)
      milestones = 0
    }

    seedErrors([.claude: .httpError(statusCode: 500), .codex: .httpError(statusCode: 502)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド保存で対象 CLI の操作エラーをクリア")
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "他 CLI に干渉しない")
    XCTAssertEqual(milestones, 1, "clearError はエラー存在時に 1 回だけ onMilestoneChange を発火")

    coord.clearError(for: .claude)
    XCTAssertEqual(milestones, 1, "clearError はエラー不在時に onMilestoneChange を発火しない")

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessFallbackThreshold, .percent90), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "切替条件の変更では非クリア")
    XCTAssertEqual(milestones, 1, "切替条件の変更では onMilestoneChange 非発火")

    seedErrors([.claude: .httpError(statusCode: 500)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, nil), scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド解除でも操作エラーをクリア")
    XCTAssertEqual(milestones, 1)

    seedErrors([.claude: .httpError(statusCode: 503)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    XCTAssertEqual(
      coord.errorByKind[.claude], .httpError(statusCode: 503),
      "非アクティブ workspace 対象の変更ではアクティブ面の操作エラーを消さない")
    XCTAssertEqual(milestones, 0)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertNil(coord.errorByKind[.claude], "アクティブ workspace 対象の保存で操作エラーをクリア")
    XCTAssertEqual(milestones, 1)
  }

  func testInactiveWorkspaceCustomCommandChangeCancelsRunningModelProbe() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-probe-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let gate = AsyncGate()
    provider.gates.set([gate])
    let probeStore = wc.harnessRuntime.modelProbeStore
    let task = Task { @MainActor in
      await probeStore.fetchModels(
        for: .codex, customAdapterCommand: .some("background-old-adapter"), condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { gate.wasCancelled })

    XCTAssertTrue(gate.wasCancelled)
    XCTAssertEqual(probeStore.status(for: .codex), .idle)
    _ = try Support.awaitMain { await task.value }
    XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .codex))
  }
}
