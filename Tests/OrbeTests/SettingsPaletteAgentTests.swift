import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {
  private var agentRow: Int { rootRow(.defaultAgent) }
  private var launchCommandsRow: Int { model().rootRowIndex(for: .agentLaunchCommands)! }

  private func moveToAgentRow(_ p: SettingsPaletteModel) {
    p.render.selected = agentRow
  }

  func testAgentSelection() {
    let p = model(defaultAgent: "claude")
    moveToAgentRow(p)
    p.render.onActivate()
    XCTAssertTrue(p.render.rows[0].label.contains("● claude"), "現 default に ●")
    XCTAssertEqual(p.render.selected, 0, "現 default の行が初期ハイライト")
    p.render.onDown()
    var set: SettingChange?
    p.onApply = { change, _ in set = change }
    p.render.onActivate()
    XCTAssertEqual(set, SettingChange(SettingKeys.defaultAgent, "codex"))
    XCTAssertTrue(p.render.rows[agentRow].label.contains("codex"), "root へ戻りエージェント行が更新される")
  }

  func testAgentUnknownDefaultResolvesToFirstDetected() {
    let p = model(defaultAgent: "gone", agents: ["claude", "codex"])
    XCTAssertTrue(p.render.rows[agentRow].label.contains("claude"), "root は未検出の生値でなく解決済みを出す")
    moveToAgentRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.map(\.label), ["● claude", "  codex", "  harness"])
    XCTAssertEqual(p.render.selected, 0)
  }

  func testAgentWhenNoCLIDetectedOffersHarness() {
    let p = model(defaultAgent: "claude", agents: [])
    moveToAgentRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.map(\.label), ["● harness"])
    XCTAssertTrue(p.render.rows[0].enabled, "外部 CLI ゼロでもハーネスを選択できる")
    XCTAssertEqual(p.render.selected, 0)
    var applied: SettingChange?
    p.onApply = { change, _ in applied = change }
    p.render.onActivate()
    XCTAssertEqual(applied, SettingChange(SettingKeys.defaultAgent, "harness"))
  }

  func testAgentPendingInitialDetectionStaysUnsetUnlessExplicitHarnessOrCLIAvailable() {
    let pending = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    XCTAssertNil(pending.resolvedAgent, "初回検出完了前はハーネスへ自動確定しない")
    XCTAssertTrue(pending.isDetectingAgent)
    XCTAssertTrue(pending.render.rows[agentRow].label.contains("CLI を検出中…"))
    XCTAssertFalse(pending.render.rows[agentRow].label.contains("harness"))
    moveToAgentRow(pending)
    pending.render.onActivate()
    XCTAssertEqual(pending.render.rows.map(\.label), ["CLI を検出中…"])
    XCTAssertEqual(pending.render.rows.map(\.enabled), [false])
    XCTAssertEqual(pending.render.hint, pending.localization.string(.onboardingHintDetecting))
    var applied: SettingChange?
    pending.onApply = { change, _ in applied = change }
    pending.render.onActivate()
    XCTAssertNil(applied, "初回検出待ち中は Enter で確定できない")

    pending.updateDetectedAgents(["claude"], hasResolved: true)
    XCTAssertFalse(pending.isDetectingAgent)
    XCTAssertEqual(pending.render.rows.map(\.label), ["● claude", "  harness"])
    XCTAssertEqual(pending.render.selected, 0)

    let explicit = model(defaultAgent: "harness", agents: [], hasResolvedCatalog: false)
    XCTAssertEqual(explicit.resolvedAgent, "harness", "harness 明示時は検出完了前でも即解決する")
    XCTAssertTrue(explicit.render.rows[agentRow].label.contains("harness"))
    moveToAgentRow(explicit)
    explicit.render.onActivate()
    XCTAssertEqual(explicit.render.rows.map(\.label), ["● harness"])

    let customCLI = model(
      defaultAgent: nil, agentCommandClaude: "claude", agents: [], hasResolvedCatalog: false)
    XCTAssertEqual(customCLI.resolvedAgent, "claude", "カスタム外部 CLI があれば過渡状態にしない")

    let resolved = model(defaultAgent: nil, agents: [], hasResolvedCatalog: true)
    XCTAssertEqual(resolved.resolvedAgent, "harness", "対の検証: 検出完了後はハーネスへ解決する")
  }

  func testPendingInitialDetectionTogglesDynamicallyOnScopeSwitchAndCustomCommand() {
    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.agentCommandCodex] = "codex --no-daemon"
    let scoped = model(
      defaultAgent: nil, agents: [], scope: .global, override: wsOverride, hasResolvedCatalog: false
    )
    XCTAssertTrue(scoped.isDetectingAgent, "global は外部 CLI 空かつ未設定のため検出待ち")
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("CLI を検出中…"))

    scoped.render.selected = 0
    scoped.render.onActivate()
    XCTAssertFalse(scoped.isDetectingAgent)
    XCTAssertEqual(scoped.resolvedAgent, "codex")
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("codex"))

    scoped.render.onActivate()
    XCTAssertTrue(scoped.isDetectingAgent)
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("CLI を検出中…"))

    let live = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    XCTAssertTrue(live.isDetectingAgent)
    live.render.selected = launchCommandsRow
    live.render.onActivate()
    live.agentLaunchCommandEditor?.selectTab("codex")
    live.agentLaunchCommandEditor?.currentDraft = "mise exec -- codex --no-daemon"
    live.render.onActivate()
    live.render.onEscape()
    XCTAssertFalse(live.isDetectingAgent)
    XCTAssertEqual(live.resolvedAgent, "codex")
    XCTAssertTrue(live.render.rows[agentRow].label.contains("codex"))
    live.render.selected = agentRow
    live.render.onActivate()
    XCTAssertEqual(live.render.rows.map(\.label), ["● codex", "  harness"])
    live.render.onEscape()

    live.render.selected = launchCommandsRow
    live.render.onActivate()
    live.agentLaunchCommandEditor?.reset()
    live.render.onEscape()
    XCTAssertTrue(live.isDetectingAgent, "カスタム起動コマンド解除で再び検出待ちへ戻る")
    XCTAssertTrue(live.render.rows[agentRow].label.contains("CLI を検出中…"))
  }

  func testUpdateDetectedAgentsLiveUpdatesRootAndAgentWhilePreservingOtherSubpalettes() {
    let rootModel = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("CLI を検出中…"))
    rootModel.updateDetectedAgents([], hasResolved: true)
    XCTAssertFalse(rootModel.isDetectingAgent)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("harness"))
    rootModel.updateDetectedAgents(["claude"], hasResolved: true)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("claude"))

    let agentModel = model(defaultAgent: "codex", agents: [], hasResolvedCatalog: false)
    moveToAgentRow(agentModel)
    agentModel.render.onActivate()
    XCTAssertEqual(agentModel.render.rows.map(\.enabled), [false])
    agentModel.updateDetectedAgents(["claude", "codex"], hasResolved: true)
    XCTAssertEqual(agentModel.render.rows.map(\.label), ["  claude", "● codex", "  harness"])
    XCTAssertEqual(agentModel.render.selected, 1, "解決直後は ● 行へ自動配置する")

    let listModel = model(
      defaultAgent: "agy", agents: ["claude", "codex", "agy"], hasResolvedCatalog: true)
    moveToAgentRow(listModel)
    listModel.render.onActivate()
    XCTAssertEqual(listModel.render.selected, 2, "前提: ● agy が選択")
    listModel.render.onUp()
    listModel.updateDetectedAgents(["codex", "agy"], hasResolved: true)
    XCTAssertEqual(listModel.render.rows.map(\.label), ["  codex", "● agy", "  harness"])
    XCTAssertEqual(listModel.render.selected, 0, "候補変化後も選択コマンド codex を維持する")
    listModel.updateDetectedAgents(["claude", "agy"], hasResolved: true)
    XCTAssertEqual(listModel.render.rows.map(\.label), ["  claude", "● agy", "  harness"])
    XCTAssertEqual(listModel.render.selected, 1, "選択コマンド消失時は ● 行へフォールバックする")

    let themeModel = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    moveToThemeRow(themeModel)
    themeModel.render.onActivate()
    themeModel.render.onDown()
    let rowsBefore = themeModel.render.rows.map(\.label)
    themeModel.updateDetectedAgents(["claude"], hasResolved: true)
    XCTAssertEqual(themeModel.render.rows.map(\.label), rowsBefore, "他サブパレットの行を壊さない")
    XCTAssertEqual(themeModel.render.selected, 1, "他サブパレットの選択位置を壊さない")
    themeModel.render.onEscape()
    XCTAssertTrue(themeModel.render.rows[agentRow].label.contains("claude"), "root 復帰時に最新結果を反映")
  }
}
