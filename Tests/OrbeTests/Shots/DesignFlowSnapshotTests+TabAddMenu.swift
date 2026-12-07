import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  /// タブ追加メニュー: 製品の根（`AppShell`）で、複数タブの連の連内「＋」からメニューを開き → 既定でない行を選んで「既定に」を
  /// 出し → 既定を替え → shell の行へ移り → 1 枚の連へ選択を移して開き直す過程を、Dark と Light で撮る。
  func testTabAddMenu() throws {
    let size = NSSize(width: 760, height: 300)
    let status = StatusRowModel()
    status.workspace = "orbe"
    status.strip = TabStrip(
      titles: ["issue-212", "o/src/Orbe", "pr-214", "pr-214", "main"],
      glyphs: [.working, nil, .waiting, nil, nil],
      segments: [0..<2, 2..<4, 4..<5],
      colorIndices: ["issue-212", "pr-214", "main"].map { WorktreeColor.index(forKey: $0) },
      names: ["issue-212", "pr-214", "main"])
    status.selection = .tab(0)
    status.location = [.dim("~/wt/issue-212/Sources/Orbe")]
    status.rollup = [("working", 2), ("waiting", 1), ("done", 1)]
    let model = AppShellModel(statusModel: status, content: NSView())
    model.windowIsMain = true
    let agents = ["claude", "codex", "agy"].map {
      AgentLaunchOption.cli(
        ResolvedAgent(command: $0, source: .detected(path: "/usr/local/bin/\($0)")))
    }
    let open = {
      let menu = TabAddMenuModel(workspaceId: UUID(), tabId: 0)
      menu.setAgents(agents, defaultCommand: "claude")
      model.tabAddMenu = menu
      model.overlay = .tabAddMenu
    }
    try flow(
      "tab_add_menu", size: size,
      render: {
        AppShell(
          model: model, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
          fontResolver: ChromeFontResolver(), localization: LocalizationStore(language: .ja))
      },
      appearances: [true, false],
      steps: [
        ("closed", {}),
        ("open", open),
        ("select_codex", { model.tabAddMenu?.move(1) }),
        ("set_default", { model.tabAddMenu?.setAgents(agents, defaultCommand: "codex") }),
        ("select_shell", { model.tabAddMenu?.move(-1) }),
        (
          "single_closed",
          {
            model.overlay = .none
            status.selection = .tab(4)
          }
        ),
        ("single_open", open),
      ])
  }
}
