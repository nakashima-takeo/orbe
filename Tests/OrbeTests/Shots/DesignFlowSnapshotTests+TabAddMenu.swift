import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  /// タブ追加メニュー: 製品の根（`AppShell`）で、履歴あり／選択／履歴 0 件減光（選択退避）／agent 0 個／英語表示／
  /// 1 枚の連での表示を Dark と Light で撮る。
  func testTabAddMenu() throws {
    let size = NSSize(width: 760, height: 300)
    let status = Self.makeTabAddMenuStatus()
    let model = AppShellModel(statusModel: status, content: NSView())
    model.windowIsMain = true
    var language: Language = .ja
    let agents = ["claude", "codex", "agy"].map {
      ResolvedAgent(command: $0, source: .detected(path: "/usr/local/bin/\($0)"))
    }
    let open: (Bool) -> Void = { canResume in
      let menu = TabAddMenuModel(workspaceId: UUID(), tabId: 0)
      menu.setAgents(agents, defaultCommand: "claude")
      menu.setCanResumeSession(canResume)
      model.tabAddMenu = menu
      model.overlay = .tabAddMenu
    }
    try flow(
      "tab_add_menu", size: size,
      render: {
        AppShell(
          model: model, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
          fontResolver: ChromeFontResolver(), localization: LocalizationStore(language: language))
      },
      appearances: [true, false],
      steps: [
        ("closed", {}),
        ("open", { open(true) }),
        ("select_codex", { model.tabAddMenu?.move(1) }),
        ("set_default", { model.tabAddMenu?.setAgents(agents, defaultCommand: "codex") }),
        ("select_resume", { model.tabAddMenu?.move(-1) }),
        ("empty_history", { model.tabAddMenu?.setCanResumeSession(false) }),
        (
          "no_agents",
          {
            model.tabAddMenu?.setAgents([], defaultCommand: nil)
            model.tabAddMenu?.setCanResumeSession(true)
          }
        ),
        (
          "en_open",
          {
            language = .en
            open(true)
          }
        ),
        ("en_select_resume", { model.tabAddMenu?.move(-1) }),
        ("en_empty_history", { model.tabAddMenu?.setCanResumeSession(false) }),
        (
          "single_closed",
          {
            language = .ja
            model.overlay = .none
            status.selection = .tab(4)
          }
        ),
        ("single_open", { open(true) }),
      ])
  }

  private static func makeTabAddMenuStatus() -> StatusRowModel {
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
    return status
  }
}
