import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// カスタムアダプタコマンドの保存・解除による `errorByKind` クリアを守る。
///
/// 壊れると何が起きるか: カスタムコマンドで解決したのに一覧・詳細の過去操作エラーが消えない、または無関係な設定変更や
/// 非アクティブ workspace への保存でアクティブ面のエラー表示が消える。
extension WindowControllerHarnessAdapterTests {
  /// `applySetting` でアクティブ workspace に効くカスタムコマンドを保存・解除すると対象 CLI のみ
  /// `errorByKind` がクリアされ `onMilestoneChange` が存在時のみ 1 回発火し、`harnessDefaultAgent` 変更や
  /// 非アクティブ workspace 対象変更ではアクティブ面の `errorByKind` を消さないことを守る。
  func testApplySettingCustomCommandClearsCoordinatorErrorForTargetKindOnly() throws {
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-err-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let coord = wc.harnessAdapterCoordinator
    var milestones = 0
    coord.onMilestoneChange = { milestones += 1 }
    let seedErrors: ([HarnessAgentKind: HarnessAdapterError]) -> Void = { errors in
      coord.applyPreviewState(errorByKind: errors)
      milestones = 0
    }

    // 1. 対象 CLI エラー存在時の保存で 1 回発火、不在時と harnessDefaultAgent 変更時は非発火・非クリア。
    seedErrors([.claude: .httpError(statusCode: 500), .codex: .httpError(statusCode: 502)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド保存で対象 CLI の操作エラーをクリア")
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "他 CLI に干渉しない")
    XCTAssertEqual(milestones, 1, "clearError はエラー存在時に 1 回だけ onMilestoneChange を発火")

    coord.clearError(for: .claude)
    XCTAssertEqual(milestones, 1, "clearError はエラー不在時に onMilestoneChange を発火しない")

    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "既定 CLI 変更では非クリア")
    XCTAssertEqual(milestones, 1, "既定 CLI 変更では onMilestoneChange 非発火")

    // 2. グローバル解除でもクリア＋1 回発火。
    seedErrors([.claude: .httpError(statusCode: 500)])
    wc.applySetting(SettingChange(SettingKeys.harnessAdapterCommandClaude, nil), scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド解除でも操作エラーをクリア")
    XCTAssertEqual(milestones, 1)

    // 3. 非アクティブ workspace 対象はアクティブ面の errorByKind を消さず、アクティブ WS 対象のみ消す。
    seedErrors([.claude: .httpError(statusCode: 503)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    XCTAssertEqual(
      coord.errorByKind[.claude], .httpError(statusCode: 503),
      "非アクティブ workspace 対象の変更ではアクティブ面の操作エラーを消さない")
    XCTAssertEqual(milestones, 0)

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertNil(coord.errorByKind[.claude], "アクティブ workspace 対象の保存で操作エラーをクリア")
    XCTAssertEqual(milestones, 1)
  }

  /// 非アクティブ workspace のカスタムコマンド変更でも、その CLI の進行中のモデル候補取得を取り消す
  /// （`ListModels` は呼び出し元 workspace のコマンドで取得するため、背面の旧コマンドの結果を書き戻さない）。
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
      wc.finalizeHarnessForTermination()
    }
    let gate = AsyncGate()
    provider.gates.set([gate])
    let probeStore = wc.harnessRuntime.modelProbeStore
    let task = Task { @MainActor in
      await probeStore.fetchModels(
        for: .codex, customAdapterCommand: .some("background-old-adapter"), force: true)
    }
    pumpMain(until: { gate.hasEntered })

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { gate.wasCancelled })

    XCTAssertTrue(gate.wasCancelled)
    XCTAssertEqual(probeStore.status(for: .codex), .idle)
    _ = try Support.awaitMain { await task.value }
    XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .codex))
  }
}
