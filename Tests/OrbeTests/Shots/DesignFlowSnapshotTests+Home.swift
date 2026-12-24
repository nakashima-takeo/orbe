import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  static let homeWindowSize = NSSize(width: 1120, height: 720)

  /// Home の画面を見せている窓の chrome。`tabs` は固定セルの右に並ぶ会話。
  static func homeStatus(tabs: [String] = []) -> StatusRowModel {
    let status = StatusRowModel()
    status.workspace = "Home"
    status.home = "Home"
    status.selection = .home
    if !tabs.isEmpty {
      status.strip = TabStrip(
        titles: tabs, tabIds: Array(tabs.indices), segments: [tabs.indices],
        colorIndices: [WorktreeColor.index(forKey: "home")])
    }
    return status
  }

  /// Home の固定のタブの画面。場所は git の外の専用フォルダ。
  static func homeStream(
    _ base: HarnessStreamModel? = nil, tip: HomeTip = .waitingAgents
  ) -> HarnessStreamModel {
    let stream = base ?? DesignSceneFixtures.harnessDraftModel()
    stream.previewSource?.workingLocation = homeLocation
    stream.reloadAll()
    let home = HomeScreenModel(tips: HomeTipRotation())
    home.tip = tip
    stream.home = home
    return stream
  }

  static let homeLocation = HarnessWorkingLocation.make(
    cwd: "/Users/demo/orbe", worktreeRoot: nil, branch: nil, home: "/Users/demo")

  static func homeShell(
    _ stream: HarnessStreamModel, status: StatusRowModel, localization: LocalizationStore
  ) -> AppShellModel {
    let screen = HarnessTabScreenView(model: stream)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, localization)
      .environment(\.chromeFontResolver, ChromeFontResolver())
    let shell = AppShellModel(statusModel: status, content: NSHostingView(rootView: screen))
    shell.windowIsMain = true
    return shell
  }

  static func homeWindow(_ shell: AppShellModel, localization: LocalizationStore) -> AppShell {
    AppShell(
      model: shell, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
      fontResolver: ChromeFontResolver(), localization: localization)
  }

  /// Home: 会話が 1 つも無い Home の画面 → 会話が並んだタブ行 → 一覧（最上段が Home 行（タブが無く減光）、2 段目が
  /// default、以下他）と、行ごとに出し分ける詳細メニュー（Home 行は改名だけ・通常行は改名／ディレクトリ／削除）を撮る。
  func testWorkspaceHome() throws {
    let localization = LocalizationStore(language: .ja)
    let workspace = WorkspacePaletteModel(localization: localization)
    let homeDir = NSHomeDirectory() + "/orbe"
    let status = Self.homeStatus()
    let shell = Self.homeShell(Self.homeStream(), status: status, localization: localization)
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
      "workspace_home", size: Self.homeWindowSize,
      render: { Self.homeWindow(shell, localization: localization) },
      appearances: [true, false],
      steps: [
        ("screen", {}),
        (
          "screen_with_tabs",
          {
            status.strip = Self.homeStatus(tabs: ["CI の失敗を調べる", "週報の下書き"]).strip
          }
        ),
        ("tab_selected", { status.selection = .tab(1) }),
        (
          "list",
          {
            status.selection = .home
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

  /// tips: 日英・レア・折り返し・始められない理由の知らせが出ている間の画面と、全文の一覧を撮る。
  func testHomeTips() throws {
    let stage = HomeTipsStage()
    try flow(
      "home_tips", size: Self.homeWindowSize, render: { stage.view },
      appearances: [true, false],
      steps: [
        ("ja", { stage.show(.startIssue) }),
        ("ja_rare", { stage.show(.rareOdds) }),
        ("ja_narrow", { stage.show(.cleanUpWorktrees, width: 560) }),
        ("en", { stage.show(.startIssue, language: .en) }),
        ("en_rare", { stage.show(.rareSounds, language: .en) }),
        ("en_narrow", { stage.show(.cleanUpWorktrees, language: .en, width: 560) }),
        (
          "notice",
          { stage.show(.stash, stream: DesignSceneFixtures.harnessDraftUninstalledCLIModel()) }
        ),
        ("banner", { stage.show(.stash, stream: HomeTipsStage.failedModel()) }),
        ("all_ja", { stage.showAll(.ja) }),
        ("all_en", { stage.showAll(.en) }),
      ])
  }
}

@MainActor
private final class HomeTipsStage {
  private(set) var view = AnyView(EmptyView())

  func show(
    _ tip: HomeTip, language: Language = .ja, width: CGFloat? = nil,
    stream: HarnessStreamModel? = nil
  ) {
    let localization = LocalizationStore(language: language)
    let shell = DesignFlowSnapshotTests.homeShell(
      DesignFlowSnapshotTests.homeStream(stream, tip: tip),
      status: DesignFlowSnapshotTests.homeStatus(), localization: localization)
    view = AnyView(
      DesignFlowSnapshotTests.homeWindow(shell, localization: localization).frame(width: width))
  }

  func showAll(_ language: Language) {
    view = AnyView(
      VStack(alignment: .leading, spacing: 0) {
        ForEach(HomeTip.allCases, id: \.self) { HomeTipLine(tip: $0) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(ChromeTranslucency().baseFill)
      .environment(\.localization, LocalizationStore(language: language)))
  }

  /// 全 CLI 未導入で始められなかった Home。
  static func failedModel() -> HarnessStreamModel {
    let failed = DesignSceneFixtures.harnessFreshConnectFailedModel()
    return HarnessStreamModel.preview(
      screenMode: .draft(banner: failed.displayedBanner), cwd: "/Users/demo/github/orbe",
      previewNow: DesignSceneFixtures.designOpenedAt,
      usageStore: DesignSceneFixtures.harnessPreviewUsageStore(),
      fresh: .init(
        presentation: DesignSceneFixtures.harnessDraftPresentation(kind: .claude, available: [])))
  }
}
