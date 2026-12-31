import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class DesignGallerySnapshotTests: ShotTestCase {

  func testRenderGallery() throws {
    try XCTSkipIf(
      ProcessInfo.processInfo.environment["ORBE_GALLERY"] == nil,
      "ギャラリー描画は ORBE_GALLERY=1 のときだけ実行する")

    let dir = outputDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let size = NSSize(width: 480, height: 520)
    for dark in [true, false] {
      let data = try XCTUnwrap(renderPNG(GalleryView(), size: size, dark: dark))
      let url = dir.appendingPathComponent(dark ? "components_dark.png" : "components_light.png")
      try data.write(to: url)
      print("[gallery] wrote \(url.path)")
    }

    let selectModel = OnboardingModel()
    selectModel.agentCommands = ["claude", "codex", "agy"]
    selectModel.selected = 0
    let cardSize = NSSize(width: 500, height: 320)
    try writePNG(
      onboardingSnapshot(selectModel), size: cardSize, name: "onboarding_select.png", dir: dir)

    let detectingModel = OnboardingModel()
    detectingModel.detecting = true
    try writePNG(
      onboardingSnapshot(detectingModel), size: cardSize, name: "onboarding_detecting.png", dir: dir
    )

    let installModel = OnboardingModel()
    installModel.agentCommands = ["claude", "codex", "agy"]
    installModel.phase = .installing
    installModel.statuses = ["claude": .done, "codex": .installing, "agy": .failed]
    try writePNG(
      onboardingSnapshot(installModel), size: cardSize, name: "onboarding_installing.png", dir: dir)

    try writePNG(
      languageSelectSnapshot(.ja), size: cardSize, name: "language_select_ja.png", dir: dir)
    try writePNG(
      languageSelectSnapshot(.en), size: cardSize, name: "language_select_en.png", dir: dir)

    func section(_ render: @MainActor (URL) throws -> Void) throws {
      try autoreleasepool { try render(dir) }
    }

    try section { try renderPaletteSnapshots(dir: $0, cardSize: cardSize) }

    try section(renderWorktreePaletteSnapshots(dir:))

    try section(renderEditorSnapshots(dir:))
    try section(renderEditorShellSnapshots(dir:))
    try section(renderEditorBarSnapshots(dir:))
    try section(renderEditorDockSnapshots(dir:))
    try section(renderEditorShellOpenFilesSnapshots(dir:))
    try section(renderEditorSearchSnapshots(dir:))
    try section(renderEditorScmSnapshots(dir:))
    try section(renderEditorPullRequestSnapshots(dir:))

    try section(renderSearchBarSnapshot(dir:))
    try section(renderCompletionSnapshot(dir:))
    try section(renderStatusRowSnapshots(dir:))
    try section(renderStatusRowSegmentSnapshots(dir:))
    try section(renderStatusRowEditorSnapshots(dir:))
    try section(renderStatusRowJobSnapshots(dir:))
    try section(renderWorkspaceCreateSnapshots(dir:))
    try section(renderUpdateSnapshots(dir:))
    try section(renderAttentionSnapshots(dir:))
    try section(renderJobListSnapshots(dir:))
    try section(renderHelpSnapshots(dir:))
    try section(renderHarnessSnapshots(dir:))
    try section(renderRemoteAccessSnapshots(dir:))
    try section(renderLinkHoverSnapshots(dir:))
    try section(renderTerminalStatusSnapshots(dir:))
  }

  private func chromeBand(_ model: StatusRowModel, size: NSSize, windowIsMain: Bool = true)
    -> some View
  {
    ZStack(alignment: .top) {
      BackgroundGlow()
      StatusRowView(model: model).frame(width: size.width, height: Chrome.barHeight)
    }
    .frame(width: size.width, height: size.height, alignment: .top)
    .environment(\.windowIsMain, windowIsMain)
  }

  func writeChromeBandPair(_ model: StatusRowModel, size: NSSize, name: String, dir: URL)
    throws
  {
    try writePNG(chromeBand(model, size: size), size: size, name: "\(name).png", dir: dir)
    try writePNG(
      chromeBand(model, size: size, windowIsMain: false), size: size,
      name: "\(name)_inactive.png", dir: dir)
  }

  var statusRowStageSize: NSSize { NSSize(width: 640, height: 520) }

  private func renderStatusRowSnapshots(dir: URL) throws {
    let size = statusRowStageSize

    let normal = StatusRowModel()
    normal.workspace = "orbe-core"
    normal.strip = TabStrip(
      titles: [
        "src/renderer", "libghostty", "tests", "docs/spec", "agent-hooks", "state-store",
        "api-docs", "hooks-spec", "perf/batching", "release-0.9", "ci-fix",
      ],
      glyphs: [
        .working, .waiting, nil, .done, .working, .working, .done, .done, nil, .done, .done,
      ])
    normal.selection = .tab(0)
    normal.rollup = [("working", 3), ("waiting", 1), ("done", 5), ("idle", 2)]
    try writeChromeBandPair(normal, size: size, name: "statusrow_normal", dir: dir)

    let overflow = StatusRowModel()
    overflow.workspace = "infra"
    let glyphCycle: [AgentStateIcon.Kind?] = [.working, .waiting, .done, nil]
    overflow.strip = TabStrip(
      titles: (0..<10).map { "terraform-apply-session-\($0)" },
      glyphs: (0..<10).map { glyphCycle[$0 % glyphCycle.count] })
    overflow.selection = .tab(6)
    overflow.location = [.dim("~/work/infra/terraform/modules/network")]
    overflow.rollup = [("working", 8), ("waiting", 2), ("idle", 15)]
    try writePNG(
      chromeBand(overflow, size: size), size: size, name: "statusrow_overflow.png", dir: dir)
  }

  private func renderStatusRowSegmentSnapshots(dir: URL) throws {
    let size = statusRowStageSize
    let glyphCycle: [AgentStateIcon.Kind?] = [.working, .waiting, .done, nil]

    let grouped = StatusRowModel()
    grouped.workspace = "storefront"
    grouped.strip = TabStrip(
      titles: [
        "s/s/checkout", "s/api", "storefront", "s/s/hooks",
        "~/d/s/fix-cart-badge", "~/d/s/f/src",
        "~/d/s/i18n-ja", "~/d/s/i/locales",
        "~/notes",
      ],
      glyphs: [.working, .waiting, nil, .working, .done, nil, .done, nil, nil],
      segments: [0..<4, 4..<6, 6..<8, 8..<9],
      colorIndices: ["storefront", "fix-cart-badge", "i18n-ja", "notes"].map {
        WorktreeColor.index(forKey: $0)
      })
    grouped.selection = .tab(3)
    grouped.location = [.dim("~/dev/storefront/src/hooks")]
    grouped.rollup = [("working", 2), ("waiting", 1), ("done", 2), ("idle", 4)]
    try writeChromeBandPair(grouped, size: size, name: "statusrow_grouped", dir: dir)

    let groupedOverflow = StatusRowModel()
    groupedOverflow.workspace = "infra"
    groupedOverflow.strip = TabStrip(
      titles: (0..<11).map { "terraform-apply-session-\($0)" },
      glyphs: (0..<11).map { glyphCycle[$0 % glyphCycle.count] },
      segments: [0..<4, 4..<8, 8..<11],
      colorIndices: ["network", "compute", "storage"].map { WorktreeColor.index(forKey: $0) })
    groupedOverflow.selection = .tab(5)
    groupedOverflow.location = [.dim("~/work/infra-worktrees/compute")]
    groupedOverflow.rollup = [("working", 3), ("waiting", 3), ("done", 3), ("idle", 2)]
    try writePNG(
      chromeBand(groupedOverflow, size: size), size: size, name: "statusrow_grouped_overflow.png",
      dir: dir)

    let groupedScroll = StatusRowModel()
    groupedScroll.workspace = "monorepo"
    groupedScroll.strip = TabStrip(
      titles: (0..<18).map { "package-\($0)" },
      glyphs: (0..<18).map { glyphCycle[$0 % glyphCycle.count] },
      segments: [0..<5, 5..<9, 9..<10, 10..<14, 14..<18],
      colorIndices: ["core", "web", "scratch", "api", "cli"].map { WorktreeColor.index(forKey: $0) }
    )
    groupedScroll.selection = .tab(2)
    groupedScroll.location = [.dim("~/dev/monorepo/packages/core")]
    groupedScroll.rollup = [("working", 5), ("waiting", 4), ("done", 5), ("idle", 4)]
    try writePNG(
      chromeBand(groupedScroll, size: size), size: size, name: "statusrow_grouped_scroll.png",
      dir: dir)

    try renderStatusRowFittingSnapshot(dir: dir)
  }

  private func renderStatusRowFittingSnapshot(dir: URL) throws {
    let size = statusRowStageSize
    let fitting = StatusRowModel()
    fitting.workspace = "orbe"
    fitting.strip = TabStrip(
      titles: ["ui", "web", "src/renderer", "~/notes"],
      glyphs: [.working, nil, .done, nil],
      segments: [0..<3, 3..<4],
      colorIndices: ["orbe", "notes"].map { WorktreeColor.index(forKey: $0) })
    fitting.selection = .tab(0)
    fitting.location = [.dim("~/dev/orbe/ui")]
    fitting.rollup = [("working", 1), ("done", 1), ("idle", 2)]
    try writePNG(
      chromeBand(fitting, size: size), size: size, name: "statusrow_fitting.png", dir: dir)
  }

  private func renderStatusRowEditorSnapshots(dir: URL) throws {
    let size = statusRowStageSize
    let editor = StatusRowModel()
    editor.workspace = "orbe"
    editor.strip = TabStrip(
      titles: ["window-look", "editor", "~/notes"],
      glyphs: [.done, .working, nil],
      segments: [0..<2, 2..<3],
      colorIndices: ["orbe", "notes"].map { WorktreeColor.index(forKey: $0) })
    editor.selection = .tab(0)
    editor.location = [.dim("~/dev/orbe/"), .text("Sources/Orbe/App/Layout/AppShell.swift")]
    editor.rollup = [("working", 1), ("done", 1), ("idle", 1)]
    try writeChromeBandPair(editor, size: size, name: "statusrow_editor", dir: dir)

    editor.editingIndex = 0
    editor.editingText = "window-look"
    try writeChromeBandPair(editor, size: size, name: "statusrow_renaming", dir: dir)

    editor.editingIndex = nil
    editor.location = StatusRowModel.parts(
      of: .pullRequest(number: 131, root: NSHomeDirectory() + "/dev/orbe"))
    try writeChromeBandPair(editor, size: size, name: "statusrow_pull_request", dir: dir)
  }

  private func renderCompletionSnapshot(dir: URL) throws {
    try writePNG(
      CompletionSideCard(
        name: "feature/tab-rename", kind: .argument,
        description: "タブ名変更の作業ブランチ。説明が複数行に渡るときも折り返して収める"
      )
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase),
      size: NSSize(width: 260, height: 200), name: "completion_sidecard.png", dir: dir)

    try writePNG(
      HStack(alignment: .top, spacing: Theme.Space.note) {
        CompletionList(model: DesignSceneFixtures.completionModel())
        DesignSceneFixtures.completionSideCard()
      }
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase),
      size: NSSize(width: 520, height: 240), name: "completion_design.png", dir: dir)
  }

  private func renderPaletteSnapshots(dir: URL, cardSize: NSSize) throws {
    let wsModel = PaletteModel()
    wsModel.fieldVisible = true
    wsModel.placeholder = "workspace を切替"
    wsModel.hint = "↵ 切替/作成   → 詳細   esc 閉じる"
    wsModel.rows = [
      wsRow("main", [("working", 2), ("waiting", 1)], "~/dev/main"),
      wsRow("infra", [("done", 3)], "~/work/infra"),
      wsRow("sandbox", [("working", 1), ("dormant", 5)], "~/dev/sandbox"),
      wsRow("restored", [("dormant", 3)], "~/dev/restored", dimmed: true),
      wsRow("archive", [], "~/archive", dimmed: true),
    ]
    try writePNG(
      paletteSnapshot(wsModel, canvas: cardSize), size: cardSize, name: "palette_workspace.png",
      dir: dir)

    let stage = NSSize(width: 640, height: 520)
    try writePNG(
      paletteOverlaySnapshot(DesignSceneFixtures.workspaceModel(), canvas: stage),
      size: stage, name: "palette_workspace_design.png", dir: dir)

    let hugModel = PaletteModel()
    hugModel.hint = "↵ 起動   → 詳細   esc 閉じる"
    hugModel.rows = [
      wsRow("claude", [("working", 2), ("waiting", 1)], "~/dev/claude"),
      wsRow("codex", [("done", 3)], "~/dev/codex"),
      wsRow("agy", [], "~/dev/agy"),
      wsRow("gemini（休眠）", [("dormant", 1)], "~/dev/gemini", dimmed: true),
    ]
    try writePNG(
      paletteSnapshot(hugModel, canvas: cardSize), size: cardSize, name: "palette_hug_few.png",
      dir: dir)

    let tall = NSSize(width: 500, height: 600)
    try writePNG(
      paletteSnapshot(manyRowPalette(fieldVisible: true), canvas: tall), size: tall,
      name: "palette_cap_field.png", dir: dir)
    try writePNG(
      paletteSnapshot(manyRowPalette(fieldVisible: false), canvas: tall), size: tall,
      name: "palette_cap_nofield.png", dir: dir)

    try renderSettingsPaletteSnapshots(dir: dir, cardSize: cardSize)
  }

  private func manyRowPalette(fieldVisible: Bool) -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = fieldVisible
    if fieldVisible {
      model.placeholder = "workspace を切替"
      model.hint = "↵ 切替/作成   → 詳細   esc 閉じる"
    } else {
      model.hint = "↵ 起動   → 詳細   esc 閉じる"
    }
    let rollups: [[(state: String, count: Int)]] = [
      [("working", 2), ("waiting", 1)], [("done", 4)], [], [("idle", 1)],
    ]
    model.rows = (0..<18).map { i in
      let name = "workspace-\(String(format: "%02d", i))"
      return wsRow(
        name, rollups[i % rollups.count], "~/dev/\(name)", dimmed: i % 7 == 6)
    }
    model.selected = 14
    return model
  }

  private func wsRow(
    _ name: String, _ rollup: [(state: String, count: Int)], _ path: String,
    dimmed: Bool = false
  ) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: name, dimmed: dimmed,
      customContent: AnyView(WorkspaceSwitcherRow(name: name, rollup: rollup, path: path)))
  }

  func writePNG<V: View>(
    _ view: V, size: NSSize, name: String, dir: URL, until ready: (() -> Bool)? = nil
  ) throws {
    let base = (name as NSString).deletingPathExtension
    for dark in [true, false] {
      let data = try XCTUnwrap(renderPNG(view, size: size, dark: dark, until: ready))
      let url = dir.appendingPathComponent(dark ? name : "\(base)_light.png")
      try data.write(to: url)
      print("[gallery] wrote \(url.path)")
    }
  }

  private func outputDir() -> URL {
    if let override = ProcessInfo.processInfo.environment["ORBE_GALLERY_DIR"] {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    return previewDir("gallery")
  }
}
