import XCTest

@testable import Orbe

/// 設定パレットの agent サブリスト（デフォルトエージェント行・root index 6）の検証。
/// `SettingsPaletteTests` の拡張として helper（`model`）を共有する。
/// 検出済み CLI と末尾のハーネスを列挙し、↵ で default を設定（他項目と同じ `onApply` 経路）。
/// 「現在のデフォルト」は `AgentLauncher` と同じ解決済みデフォルト（設定値が利用可能ならそれ、無ければ先頭）。
@MainActor
extension SettingsPaletteTests {
  /// root からエージェント行（index 6）まで ↓ で降りる。
  private func moveToAgentRow(_ p: SettingsPaletteModel) {
    for _ in 0..<5 { p.render.onDown() }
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
    XCTAssertTrue(p.render.rows[6].label.contains("codex"), "root へ戻りエージェント行が更新される")
  }

  /// 完了条件 1・2: 現 default が先頭でなくても ● と初期ハイライトがその行に揃って乗る。
  func testAgentHighlightAndMarkerLandOnCurrentDefault() {
    let p = model(defaultAgent: "codex", agents: ["claude", "codex", "agy"])
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.selected, 1, "現 default（codex）の行がハイライト")
    XCTAssertEqual(p.render.rows.map(\.label), ["  claude", "● codex", "  agy", "  ハーネス"])
  }

  /// 完了条件 3: 未設定でも検出先頭へ解決し、●/ハイライト/root 表示がその値を指す。
  func testAgentUnsetResolvesToFirstDetected() {
    let p = model(defaultAgent: nil, agents: ["claude", "codex"])
    XCTAssertTrue(p.render.rows[6].label.contains("claude"), "root も解決済みデフォルトを出す")
    XCTAssertFalse(p.render.rows[6].label.contains("（未設定）"))
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● claude", "  codex", "  ハーネス"])
    XCTAssertEqual(p.render.selected, 0)
    XCTAssertEqual(
      AgentLauncher.resolveDefault(configured: nil, available: ["claude", "codex"]), "claude",
      "起動側の解決規則と同じキー")
  }

  /// 完了条件 3: 設定値が未検出（消えた CLI）でも検出先頭へ解決する。
  func testAgentUnknownDefaultResolvesToFirstDetected() {
    let p = model(defaultAgent: "gone", agents: ["claude", "codex"])
    XCTAssertTrue(p.render.rows[6].label.contains("claude"), "root は未検出の生値でなく解決済みを出す")
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● claude", "  codex", "  ハーネス"])
    XCTAssertEqual(p.render.selected, 0)
  }

  // MARK: - agent: 外部 CLI 未検出でもハーネスを選択可能

  func testAgentWhenNoCLIDetectedOffersHarness() {
    let p = model(defaultAgent: "claude", agents: [])  // 外部 CLI 検出ゼロ
    moveToAgentRow(p)
    p.render.onActivate()  // agent へ
    XCTAssertEqual(p.render.rows.map(\.label), ["● ハーネス"])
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
    XCTAssertTrue(pending.render.rows[6].label.contains("CLI を検出中…"))
    XCTAssertFalse(pending.render.rows[6].label.contains("ハーネス"))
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
    XCTAssertEqual(pending.render.rows.map(\.label), ["● claude", "  ハーネス"])
    XCTAssertEqual(pending.render.selected, 0)

    let explicit = model(defaultAgent: "harness", agents: [], hasResolvedCatalog: false)
    XCTAssertEqual(explicit.resolvedAgent, "harness", "harness 明示時は検出完了前でも即解決する")
    XCTAssertTrue(explicit.render.rows[6].label.contains("ハーネス"))
    moveToAgentRow(explicit)
    explicit.render.onActivate()
    XCTAssertEqual(explicit.render.rows.map(\.label), ["● ハーネス"])

    let customCLI = model(
      defaultAgent: nil, agentCommandClaude: "claude", agents: [], hasResolvedCatalog: false)
    XCTAssertEqual(customCLI.resolvedAgent, "claude", "カスタム外部 CLI があれば過渡状態にしない")

    let resolved = model(defaultAgent: nil, agents: [], hasResolvedCatalog: true)
    XCTAssertEqual(resolved.resolvedAgent, "harness", "対の検証: 検出完了後はハーネスへ解決する")
  }
}
