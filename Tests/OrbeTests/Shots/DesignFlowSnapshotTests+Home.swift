import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  /// Home: タブ 0 枚の Home の空の画面 → 最上段の Home 行（タブが無く減光）→ 2 段目の default → 他、の一覧と、
  /// 行ごとに出し分ける詳細メニュー（Home 行は改名だけ・通常行は改名／ディレクトリ／削除）を撮る。
  func testWorkspaceHome() throws {
    let size = NSSize(width: 640, height: 320)
    let localization = LocalizationStore(language: .ja)
    let workspace = WorkspacePaletteModel(localization: localization)
    let homeDir = NSHomeDirectory() + "/orbe"
    let status = StatusRowModel()
    status.workspace = "Home"
    let shell = AppShellModel(statusModel: status, content: NSView())
    shell.contentIsEmpty = true
    let items = [
      WorkspacePaletteModel.Item(
        index: 2, name: "Home", isActive: true, dir: homeDir, canSetDir: false,
        canClose: false, live: .init(rollup: [], dormant: true)),
      WorkspacePaletteModel.Item(
        index: 0, name: "default", isActive: false, dir: NSHomeDirectory(), canSetDir: true,
        canClose: true, live: .init(rollup: [(state: "working", count: 1)], dormant: false)),
      WorkspacePaletteModel.Item(
        index: 1, name: "infra", isActive: false, dir: NSHomeDirectory() + "/code/infra",
        canSetDir: true, canClose: true, live: .init(rollup: [], dormant: false)),
    ]
    try flow(
      "workspace_home", size: size,
      render: {
        AppShell(
          model: shell, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
          fontResolver: ChromeFontResolver(), localization: localization)
      },
      steps: [
        ("empty", {}),
        (
          "list",
          {
            workspace.setItems(items)
            workspace.selectActiveRow()
            shell.workspacePalette = workspace
            shell.overlay = .workspacePalette
          }
        ),
        (
          "home_submenu",
          {
            workspace.render.selected = 0  // Home 行へ
            _ = workspace.render.onRight()
          }
        ),
        ("back", { workspace.render.onLeft() }),
        (
          "regular_submenu",
          {
            workspace.render.selected = 1  // default 行へ
            _ = workspace.render.onRight()
          }
        ),
      ])
  }
}
