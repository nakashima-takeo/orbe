import AppKit
import XCTest

@testable import Orbe

extension StatusRowModel {
  static func jobTabs() -> StatusRowModel {
    let status = StatusRowModel()
    status.workspace = "orbe"
    status.strip = TabStrip(
      titles: [
        "タブの印を設計", "swift test", "orbe", "IME 変換の修正", "codex", "依存の更新", "swift build",
        "週次レポート",
      ],
      glyphs: [.working, nil, nil, .waiting, .working, .waiting, nil, nil],
      segments: [0..<3, 3..<5, 5..<7, 7..<8],
      colorIndices: [37, 40, 31, 0], names: ["orbe", "fix-ime", "deps", "report"], jobStart: 2)
    status.selection = .tab(0)
    status.location = [.dim("~/github/orbe")]
    status.rollup = [("working", 2), ("waiting", 1)]
    return status
  }
}

extension DesignFlowSnapshotTests {
  func testJobTabs() throws {
    let status = StatusRowModel.jobTabs()
    let model = AppShellModel(statusModel: status, content: NSView())
    model.windowIsMain = true
    try flow(
      "job_tabs", size: NSSize(width: 1120, height: 130),
      render: {
        AppShell(
          model: model, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
          fontResolver: ChromeFontResolver(), localization: LocalizationStore(language: .ja))
      },
      appearances: [true, false],
      steps: [
        ("select_left", {}),
        ("select_job_group", { status.selection = .tab(5) }),
        ("select_job_single", { status.selection = .tab(7) }),
        ("single_not_main", { model.windowIsMain = false }),
        ("group_not_main", { status.selection = .tab(5) }),
        (
          "rename_job",
          {
            model.windowIsMain = true
            status.editingIndex = 5
            status.editingText = "依存の更新"
          }
        ),
      ])
  }
}
