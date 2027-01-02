import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class DesignFlowSnapshotTests: ShotTestCase {

  private var dir: URL!
  private let cardSize = NSSize(width: 500, height: 320)

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipIf(
      ProcessInfo.processInfo.environment["ORBE_FLOWS"] == nil,
      "flow 描画は ORBE_FLOWS=1 のときだけ実行する")
    dir = previewDir("flows")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  func testPaletteNav() throws {
    let nav = PaletteModel()
    nav.hint = "↵ 起動   → 詳細   esc 閉じる"
    nav.rows = [
      .init(label: "● claude", chevron: true),
      .init(label: "  codex", chevron: true),
      .init(label: "CLI が見つかりません", enabled: false),
      .init(label: "  agy", chevron: true),
    ]
    try flow(
      "palette_nav", size: cardSize, render: { paletteSnapshot(nav, canvas: cardSize) },
      steps: [
        ("start", {}),
        ("down", { nav.move(1) }),
        ("down", { nav.move(1) }),
        ("down", { nav.move(1) }),
        ("up", { nav.move(-1) }),
      ])
  }

  func testPaletteDrill() throws {
    let agents: [AgentLaunchOption] = [
      .cli(ResolvedAgent(command: "claude", source: .detected(path: "/usr/local/bin/claude"))),
      .cli(ResolvedAgent(command: "codex", source: .detected(path: "/usr/local/bin/codex"))),
      .cli(ResolvedAgent(command: "agy", source: .detected(path: "/usr/local/bin/agy"))),
    ]
    let palette = AgentPaletteModel()
    try flow(
      "palette_drill", size: cardSize,
      render: { paletteSnapshot(palette.render, canvas: cardSize) },
      steps: [
        ("list", { palette.setAgents(agents, defaultCommand: "claude") }),
        ("drill", { palette.drillIn() }),
        ("back", { palette.goBack() }),
      ])
  }

  func testOnboardingInstall() throws {
    let onboarding = OnboardingModel()
    let commands = ["claude", "codex", "agy"]
    try flow(
      "onboarding_install", size: cardSize, render: { onboardingSnapshot(onboarding) },
      steps: [
        ("select", { onboarding.setCommands(commands) }),
        ("installing", { onboarding.beginInstalling() }),
        ("claude_run", { onboarding.setStatus("claude", .installing) }),
        (
          "claude_done",
          {
            onboarding.setStatus("claude", .done)
            onboarding.setStatus("codex", .installing)
          }
        ),
        (
          "codex_failed",
          {
            onboarding.setStatus("codex", .failed)
            onboarding.setStatus("agy", .installing)
          }
        ),
        ("agy_done", { onboarding.setStatus("agy", .done) }),
      ])
  }

  func testCompletionScroll() throws {
    let completion = CompletionListModel()
    completion.choices = CompletionList.displayOrdered([
      CompletionChoice(
        value: "status", description: "作業ツリーの状態を表示", insertValue: nil, type: "subcommand"),
      CompletionChoice(
        value: "commit", description: "ステージした変更を記録", insertValue: nil, type: "subcommand"),
      CompletionChoice(
        value: "checkout", description: "ブランチ切替・ファイル復元", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "main", description: "", insertValue: nil, type: nil),
      CompletionChoice(value: "feature/tab-rename", description: "", insertValue: nil, type: nil),
      CompletionChoice(value: "fix/tab-overflow", description: "", insertValue: nil, type: nil),
      CompletionChoice(value: "release/0.2.0", description: "", insertValue: nil, type: nil),
      CompletionChoice(value: "README.md", description: "", insertValue: nil, type: "file"),
      CompletionChoice(value: "--oneline", description: "", insertValue: nil, type: "option"),
      CompletionChoice(
        value: "--graph", description: "コミットグラフを ASCII で描画", insertValue: nil, type: "option"),
    ])
    try flow(
      "completion_scroll", size: NSSize(width: 320, height: 300),
      render: { completionSnapshot(completion) },
      steps: [
        ("top", { completion.selected = 0 }),
        ("down2", { completion.selected = 2 }),
        ("down4", { completion.selected = 4 }),
        ("down6", { completion.selected = 6 }),
        ("down8", { completion.selected = 8 }),
        ("bottom", { completion.selected = 9 }),
      ])
  }

  func testWorkspaceFilter() throws {
    let workspace = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    let items = [
      WorkspacePaletteModel.Item(
        id: UUID(), name: "main", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
      WorkspacePaletteModel.Item(
        id: UUID(), name: "infra", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
      WorkspacePaletteModel.Item(
        id: UUID(), name: "archive", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: true)),
    ]
    try flow(
      "workspace_filter", size: cardSize,
      render: { paletteSnapshot(workspace.render, canvas: cardSize) },
      steps: [
        ("list", { workspace.setItems(items) }),
        (
          "filter_in",
          {
            workspace.render.query = "in"
            workspace.render.onQueryChange()
          }
        ),
        (
          "create",
          {
            workspace.render.query = "newproj"
            workspace.render.onQueryChange()
          }
        ),
        (
          "create_long",
          {
            workspace.render.query = "very-long-workspace-name-that-overflows-the-row"
            workspace.render.onQueryChange()
          }
        ),
        (
          "reset",
          {
            workspace.render.query = ""
            workspace.render.onQueryChange()
          }
        ),
      ])
  }

  func testWorkspaceLiveStatus() throws {
    let workspace = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    let (orbe, infra, docs) = (UUID(), UUID(), UUID())
    let items = [
      WorkspacePaletteModel.Item(
        id: orbe, name: "orbe", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [(state: "done", count: 1)], dormant: false)),
      WorkspacePaletteModel.Item(
        id: infra, name: "orbe-infra", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [(state: "dormant", count: 2)], dormant: true)),
      WorkspacePaletteModel.Item(
        id: docs, name: "docs", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
    ]
    try flow(
      "workspace_live_status", size: cardSize,
      render: { paletteSnapshot(workspace.render, canvas: cardSize) },
      steps: [
        ("list", { workspace.setItems(items) }),
        (
          "filter",
          {
            workspace.render.query = "orbe"
            workspace.render.onQueryChange()
          }
        ),
        ("select", { workspace.render.onDown() }),
        (
          "materialize",
          {
            workspace.updateLiveStates([
              orbe: .init(rollup: [(state: "done", count: 1)], dormant: false),
              infra: .init(
                rollup: [(state: "working", count: 1), (state: "dormant", count: 1)],
                dormant: false),
              docs: .init(rollup: [], dormant: false),
            ])
          }
        ),
        (
          "settle",
          {
            workspace.updateLiveStates([
              orbe: .init(rollup: [], dormant: false),
              infra: .init(
                rollup: [(state: "idle", count: 1), (state: "dormant", count: 1)], dormant: false),
              docs: .init(rollup: [], dormant: false),
            ])
          }
        ),
      ])
  }

  func testWorkspaceRename() throws {
    let workspace = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    let items = [
      WorkspacePaletteModel.Item(
        id: UUID(), name: "main", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
      WorkspacePaletteModel.Item(
        id: UUID(), name: "infra-experiments", isActive: false, dir: "/Users/me/code/infra",
        canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
    ]
    try flow(
      "workspace_rename", size: cardSize,
      render: { paletteSnapshot(workspace.render, canvas: cardSize) },
      steps: [
        ("list", { workspace.setItems(items) }),
        ("select", { workspace.render.selected = 1 }),
        ("submenu", { _ = workspace.render.onRight() }),
        ("rename", { workspace.render.onActivate() }),
      ])
  }

  func testPaletteLowWindow() throws {
    let names = [
      "main", "infra", "archive", "staging", "prod", "hotfix", "experiment", "docs",
      "sandbox", "review", "release", "backup", "analytics", "mobile", "api", "web", "data", "ml",
    ]
    let items = names.enumerated().map { i, n in
      WorkspacePaletteModel.Item(
        id: UUID(), name: n, isActive: i == 0, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false))
    }
    let workspace = WorkspacePaletteModel(localization: LocalizationStore(language: .ja))
    let canvas = NSSize(width: 500, height: 300)
    var stage = canvas
    try flow(
      "palette_low_window", size: canvas,
      render: {
        paletteOverlaySnapshot(workspace.render, canvas: stage)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .background(Color.theme.bgBase)
      },
      steps: [
        ("few", { workspace.setItems(Array(items.prefix(3))) }),
        ("many", { workspace.setItems(items) }),
        ("select_last", { workspace.render.selected = items.count - 1 }),
        ("shrink", { stage = NSSize(width: 500, height: 240) }),
      ])
  }

}

extension DesignFlowSnapshotTests {
  func flow<V: View>(
    _ name: String, size: NSSize, render: () -> V,
    until ready: (() -> Bool)? = nil, appearances: [Bool] = [true],
    steps: [(label: String, action: () -> Void)]
  ) throws {
    for (idx, step) in steps.enumerated() {
      step.action()
      for dark in appearances {
        let data = try XCTUnwrap(renderPNG(render(), size: size, dark: dark, until: ready))
        let url = dir.appendingPathComponent(
          String(format: "%@_%02d_%@%@.png", name, idx, step.label, dark ? "" : "_light"))
        try data.write(to: url)
        print("[flow] wrote \(url.path)")
      }
    }
  }
}
