import XCTest

@testable import Orbe

/// 設定パレットの agent サブリスト（デフォルトエージェント行・root index 6）の検証。
/// `SettingsPaletteTests` の拡張として helper（`model`）を共有する。
/// 検出済み CLI と末尾のハーネスを列挙し、↵ で default を設定（他項目と同じ `onApply` 経路）。
/// 「現在のデフォルト」は `AgentLauncher` と同じ解決済みデフォルト（設定値が利用可能ならそれ、無ければ先頭）。
@MainActor
extension SettingsPaletteTests {
  private var agentRow: Int { rootRow(.defaultAgent) }
  private var launchCommandsRow: Int { model().rootRowIndex(for: .agentLaunchCommands)! }

  /// root のエージェント行を選択する。
  private func moveToAgentRow(_ p: SettingsPaletteModel) {
    p.render.selected = agentRow
  }

  // MARK: - agent: サブリスト選択

  func testAgentSelection() {
    let p = model(defaultAgent: "claude")
    moveToAgentRow(p)
    p.render.onActivate()  // 潜る
    XCTAssertTrue(p.render.rows[0].label.contains("● claude"), "現 default に ●")
    XCTAssertEqual(p.render.selected, 0, "現 default の行が初期ハイライト")
    p.render.onDown()  // codex へ
    var set: SettingChange?
    p.onApply = { change, _ in set = change }
    p.render.onActivate()  // 設定（onApply 経由）
    XCTAssertEqual(set, SettingChange(SettingKeys.defaultAgent, "codex"))
    XCTAssertTrue(p.render.rows[agentRow].label.contains("codex"), "root へ戻りエージェント行が更新される")
  }

  /// 完了条件 1・2: 現 default が先頭でなくても ● と初期ハイライトがその行に揃って乗る。
  func testAgentHighlightAndMarkerLandOnCurrentDefault() {
    let p = model(defaultAgent: "codex", agents: ["claude", "codex", "agy"])
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.selected, 1, "現 default（codex）の行がハイライト")
    XCTAssertEqual(p.render.rows.map(\.label), ["  claude", "● codex", "  agy", "  harness"])
  }

  /// 完了条件 3: 未設定でも検出先頭へ解決し、●/ハイライト/root 表示がその値を指す。
  func testAgentUnsetResolvesToFirstDetected() {
    let p = model(defaultAgent: nil, agents: ["claude", "codex"])
    XCTAssertTrue(p.render.rows[agentRow].label.contains("claude"), "root も解決済みデフォルトを出す")
    XCTAssertFalse(p.render.rows[agentRow].label.contains("（未設定）"))
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● claude", "  codex", "  harness"])
    XCTAssertEqual(p.render.selected, 0)
    XCTAssertEqual(
      AgentLauncher.resolveDefault(configured: nil, available: ["claude", "codex"]), "claude",
      "起動側の解決規則と同じキー")
  }

  /// 完了条件 3: 設定値が未検出（消えた CLI）でも検出先頭へ解決する。
  func testAgentUnknownDefaultResolvesToFirstDetected() {
    let p = model(defaultAgent: "gone", agents: ["claude", "codex"])
    XCTAssertTrue(p.render.rows[agentRow].label.contains("claude"), "root は未検出の生値でなく解決済みを出す")
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● claude", "  codex", "  harness"])
    XCTAssertEqual(p.render.selected, 0)
  }

  // MARK: - agent: 外部 CLI 未検出でもハーネスを選択可能

  func testAgentWhenNoCLIDetectedOffersHarness() {
    let p = model(defaultAgent: "claude", agents: [])  // 外部 CLI 検出ゼロ
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● harness"])
    XCTAssertTrue(p.render.rows[0].enabled, "外部 CLI ゼロでもハーネスを選択できる")
    XCTAssertEqual(p.render.selected, 0)
    var applied: SettingChange?
    p.onApply = { change, _ in applied = change }
    p.render.onActivate()  // Enter → harness を設定
    XCTAssertEqual(applied, SettingChange(SettingKeys.defaultAgent, "harness"))
  }

  /// 初回 CLI 検出完了前かつ外部 CLI 空の過渡状態では `default-agent = "harness"` 明示時を除き
  /// `resolvedAgent == nil`（root・サブパレットとも「CLI を検出中…」で確定不可）となり、
  /// 検出完了時に開いたまま候補一覧と `●`＋初期ハイライトへ差し替わる。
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

  /// 初回検出未完了（`hasResolvedCatalog == false`）のままでも、スコープ切替や同一パレット内での
  /// カスタム起動コマンド設定・解除に追随して `isDetectingAgent` が動的に解除・復帰する。
  func testPendingInitialDetectionTogglesDynamicallyOnScopeSwitchAndCustomCommand() {
    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.agentCommandCodex] = "codex --no-daemon"
    let scoped = model(
      defaultAgent: nil, agents: [], scope: .global, override: wsOverride, hasResolvedCatalog: false
    )
    XCTAssertTrue(scoped.isDetectingAgent, "global は外部 CLI 空かつ未設定のため検出待ち")
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("CLI を検出中…"))

    // スコープを workspace へ反転するとカスタム起動コマンドが効き検出待ちが解除される。
    scoped.render.selected = 0
    scoped.render.onActivate()
    XCTAssertFalse(scoped.isDetectingAgent)
    XCTAssertEqual(scoped.resolvedAgent, "codex")
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("codex"))

    scoped.render.onActivate()  // global へ戻すと再び検出待ち
    XCTAssertTrue(scoped.isDetectingAgent)
    XCTAssertTrue(scoped.render.rows[agentRow].label.contains("CLI を検出中…"))

    // 同一パレット内でカスタム起動コマンドを設定・解除しても動的に解除・復帰する。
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

  /// `updateDetectedAgents(_:hasResolved:)` が `.root` のライブ更新、`.agent` の検出中→`●` 行自動配置・
  /// 一覧表示中の選択コマンド維持と消失時 `●` 行フォールバック、他サブパレット表示中の非干渉を守る。
  func testUpdateDetectedAgentsLiveUpdatesRootAndAgentWhilePreservingOtherSubpalettes() {
    // 1. .root 表示中に初回検出完了（0 件→ハーネス）および後続 PATH 変化がライブ反映される。
    let rootModel = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("CLI を検出中…"))
    rootModel.updateDetectedAgents([], hasResolved: true)
    XCTAssertFalse(rootModel.isDetectingAgent)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("harness"))
    rootModel.updateDetectedAgents(["claude"], hasResolved: true)
    XCTAssertTrue(rootModel.render.rows[agentRow].label.contains("claude"))

    // 2. .agent 検出待ちから解決済みへ遷移したとき、先頭以外の ● 行へ自動配置される。
    let agentModel = model(defaultAgent: "codex", agents: [], hasResolvedCatalog: false)
    moveToAgentRow(agentModel)
    agentModel.render.onActivate()
    XCTAssertEqual(agentModel.render.rows.map(\.enabled), [false])
    agentModel.updateDetectedAgents(["claude", "codex"], hasResolved: true)
    XCTAssertEqual(agentModel.render.rows.map(\.label), ["  claude", "● codex", "  harness"])
    XCTAssertEqual(agentModel.render.selected, 1, "解決直後は ● 行へ自動配置する")

    // 3. .agent 一覧表示中の PATH 変化では選択コマンドを維持し、選択コマンド消失時は ● 行へ戻す。
    let listModel = model(
      defaultAgent: "agy", agents: ["claude", "codex", "agy"], hasResolvedCatalog: true)
    moveToAgentRow(listModel)
    listModel.render.onActivate()
    XCTAssertEqual(listModel.render.selected, 2, "前提: ● agy が選択")
    listModel.render.onUp()  // codex（index 1）へ移動
    listModel.updateDetectedAgents(["codex", "agy"], hasResolved: true)
    XCTAssertEqual(listModel.render.rows.map(\.label), ["  codex", "● agy", "  harness"])
    XCTAssertEqual(listModel.render.selected, 0, "候補変化後も選択コマンド codex を維持する")
    listModel.updateDetectedAgents(["claude", "agy"], hasResolved: true)
    XCTAssertEqual(listModel.render.rows.map(\.label), ["  claude", "● agy", "  harness"])
    XCTAssertEqual(listModel.render.selected, 1, "選択コマンド消失時は ● 行へフォールバックする")

    // 4. 他サブパレット（.theme）表示中は面・選択を邪魔せず、root 復帰時に最新検出結果を反映する。
    let themeModel = model(defaultAgent: nil, agents: [], hasResolvedCatalog: false)
    moveToThemeRow(themeModel)
    themeModel.render.onActivate()
    themeModel.render.onDown()  // Dark（index 1）
    let rowsBefore = themeModel.render.rows.map(\.label)
    themeModel.updateDetectedAgents(["claude"], hasResolved: true)
    XCTAssertEqual(themeModel.render.rows.map(\.label), rowsBefore, "他サブパレットの行を壊さない")
    XCTAssertEqual(themeModel.render.selected, 1, "他サブパレットの選択位置を壊さない")
    themeModel.render.onEscape()
    XCTAssertTrue(themeModel.render.rows[agentRow].label.contains("claude"), "root 復帰時に最新結果を反映")
  }
}
