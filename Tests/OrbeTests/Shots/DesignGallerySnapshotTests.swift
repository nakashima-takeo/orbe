import OrbeSound
import SwiftUI
import XCTest

@testable import Orbe

/// 撮影道具であってテストではない（仕様を判定しない・CI では skip）。
/// デザイン部品ライブラリの「見て直す」ループ用ギャラリー・スナップショッタ。
/// 各部品を fixture で状態を置いて Light/Dark の見た目を撮る（静止・アサートはしない・AI/人間が見る）。
/// 振る舞い（アクションが状態を生む過程）は `DesignFlowSnapshotTests` が連番で撮る。
/// 低レベル描画・出力先・カードの地は `SnapshotTestCase`（基底）が持つ。
/// 通常の `swift test` を汚さないよう `ORBE_GALLERY=1` でゲート。
/// 出力先: <repo>/.preview/gallery（gitignore 済）。$ORBE_GALLERY_DIR で上書き可。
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

    // Onboarding カード（select / installing）を別 PNG で。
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

    // 初回言語選択カード（ja / en）。雛形 Onboarding と同じ器・幅・余白で、各言語が現在言語で自らを描く。
    try writePNG(
      languageSelectSnapshot(.ja), size: cardSize, name: "language_select_ja.png", dir: dir)
    try writePNG(
      languageSelectSnapshot(.en), size: cardSize, name: "language_select_en.png", dir: dir)

    // まとまりを 1 つ撮り終えるごとに、そこで使った窓を手放す。まとまりの途中では手放さない——同じ面やモデルを続けて撮る
    // ので、窓が消えると、面は git の変化を受け取らなくなり、押下中のキーなどの状態も消える。
    func section(_ render: @MainActor (URL) throws -> Void) throws {
      try autoreleasepool { try render(dir) }
    }

    try section { try renderPaletteSnapshots(dir: $0, cardSize: cardSize) }

    try section(renderWorktreePaletteSnapshots(dir:))
    try section(renderTaskPaletteSnapshots(dir:))

    // エディター面は StatusRow の段より前に撮る。連（segments）の段を撮った後は、この test の中で
    // main queue のブロックが入れ子の run loop で捌かれなくなり（原因未特定・test 内の状態）、
    // git の子プロセスの完了（main へ dispatch）を待つ骨の fixture が揃わない。
    try section(renderEditorSnapshots(dir:))
    try section(renderEditorShellSnapshots(dir:))
    try section(renderEditorBarSnapshots(dir:))
    try section(renderEditorDockSnapshots(dir:))
    try section(renderEditorShellOpenFilesSnapshots(dir:))
    try section(renderEditorSearchSnapshots(dir:))
    try section(renderEditorScmSnapshots(dir:))
    try section(renderEditorPullRequestSnapshots(dir:))

    // SearchBar（empty / typing / no-match / match / overflow）。
    try writePNG(
      SearchBarFixtures.gallery(), size: NSSize(width: 320, height: 320),
      name: "searchbar.png", dir: dir)

    try section(renderCompletionSnapshot(dir:))
    try section(renderStatusRowSnapshots(dir:))
    try section(renderStatusRowSegmentSnapshots(dir:))
    try section(renderStatusRowEditorSnapshots(dir:))
    try section(renderBoardSnapshots(dir:))
    try section(renderWorkspaceCreateSnapshots(dir:))
    try section(renderUpdateSnapshots(dir:))
    try section(renderAttentionSnapshots(dir:))
    try section(renderHelpSnapshots(dir:))
    try section(renderHarnessSnapshots(dir:))
    try section(renderLinkHoverSnapshots(dir:))
  }

  /// StatusRow（最上段 chrome）の状態。gallery は borderless 窓なので信号機は無く、
  /// タブ・色・shrink・overflow・ストリップを検証する（信号機整列は実窓ハーネスで詰める）。
  /// 実アプリ同様に、ステージ（640×520）の BackgroundGlow の上へ重ねて撮る
  /// （TopBar は透明背景で、ambient の減衰はステージ全体の寸法に依存するため帯だけで描かない）。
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

  /// 前面の姿（`<name>`）と、窓が main でない退いた姿（`<name>_inactive`）を対で書く。
  private func writeChromeBandPair(_ model: StatusRowModel, size: NSSize, name: String, dir: URL)
    throws
  {
    try writePNG(chromeBand(model, size: size), size: size, name: "\(name).png", dir: dir)
    try writePNG(
      chromeBand(model, size: size, windowIsMain: false), size: size,
      name: "\(name)_inactive.png", dir: dir)
  }

  /// StatusRow の撮影ステージ寸法（chrome 帯 28+28 ＋ 空のターミナル領域）。
  private var statusRowStageSize: NSSize { NSSize(width: 640, height: 520) }

  /// 連を持たない（全タブ単独）段——通常と overflow。
  private func renderStatusRowSnapshots(dir: URL) throws {
    let size = statusRowStageSize

    // 通常: Terminal シーンの代表 fixture（11 タブ・ストリップ 3/1/5/2・cwd なし）。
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

    // overflow: 多数タブ＋長いタブ名（maxWidth cap＋shrink＋末尾省略）。状態グリフ各色を巡回。cwd あり。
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

  /// 同 worktree のタブが連なる段——識別バー・区切り線・連の中の選択セル・床 40。
  private func renderStatusRowSegmentSnapshots(dir: URL) throws {
    let size = statusRowStageSize
    let glyphCycle: [AgentStateIcon.Kind?] = [.working, .waiting, .done, nil]

    // grouped: storefront の代表構成——同 worktree の連（4・2・2）＋管理外の単独 1。
    // 連の中の選択セル・識別バー・区切り線・単独セルを確認する。cwd あり。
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

    // grouped overflow: 長い名前 × 3 連（4+4+3）で全タブが床 40、バー幅ぶん器が広い状態。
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

    // grouped scroll: 全タブが床 40 でも収まらず横スクロールへ回る段。行端でタブが切れる位置
    // （枠 1px ぶんクリップを広げるため、行端から 4＝余白 5 − 枠 1）と、先頭の連の枠が切られずに
    // 出ることを見る。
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

  /// fitting: 行に余る枚数で、幅が自然幅そのままに出る段。2〜3 文字のタブは床 40 に持ち上がり、
  /// 短い名前ばかりの連でもセルが潰れないことを見る（溢れた段だけでは床が shrink に隠れて見えない）。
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

  /// エディター焦点の段——ボードのセル・2 トーンの現在地と PR の diff の現在地・選択タブの done グリフ。renaming は改名中の
  /// 選択面。
  private func renderStatusRowEditorSnapshots(dir: URL) throws {
    let size = statusRowStageSize
    let editor = StatusRowModel()
    editor.workspace = "orbe"
    editor.boardLabel = "orbe"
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

  /// 補完のサイドカード単体と、候補パネル＋サイドカードの 2 枚組。cap 超過のスクロール追従は flow の `completion_scroll` が撮る。
  private func renderCompletionSnapshot(dir: URL) throws {
    // side card は CompletionList の外（AppKit 配置）なので単体で 1 枚撮る。
    try writePNG(
      CompletionSideCard(
        name: "feature/tab-rename", kind: .argument,
        description: "タブ名変更の作業ブランチ。説明が複数行に渡るときも折り返して収める"
      )
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase),
      size: NSSize(width: 260, height: 200), name: "completion_sidecard.png", dir: dir)

    // Autocomplete シーン（候補パネル＋サイドカードの 2 枚組）。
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

  /// パレット各状態（Workspace・少数行ハグ・多数行 cap）を撮る。AgentPalette の一覧と詳細は flow の
  /// `palette_drill` が本物の `AgentPaletteModel` で撮る。
  private func renderPaletteSnapshots(dir: URL, cardSize: NSSize) throws {
    // WorkspacePalette 一覧（フィルタ欄＋WS切替行：名前＋インラインチップ＋パス）。
    let wsModel = PaletteModel()
    wsModel.fieldVisible = true
    wsModel.placeholder = "workspace を切替"
    wsModel.hint = "↵ 切替/作成   → 詳細   esc 閉じる"
    wsModel.rows = [
      wsRow("main", [("working", 2), ("waiting", 1)], "~/dev/main"),
      wsRow("infra", [("done", 3)], "~/work/infra"),
      // 混在 workspace: 背景 spawn で 1 枚だけ起きた行。live と dormant のチップを併記し減光しない。
      wsRow("sandbox", [("working", 1), ("dormant", 5)], "~/dev/sandbox"),
      // 完全休眠（復元のみ）: 減光＋dormant チップ。
      wsRow("restored", [("dormant", 3)], "~/dev/restored", dimmed: true),
      // 0 タブ休眠: 減光のみ・チップなし。
      wsRow("archive", [], "~/archive", dimmed: true),
    ]
    try writePNG(
      paletteSnapshot(wsModel, canvas: cardSize), size: cardSize, name: "palette_workspace.png",
      dir: dir)

    // WorkspaceSwitcher シーン（ステージ 640×520・overlay ごと）。
    let stage = NSSize(width: 640, height: 520)
    try writePNG(
      paletteOverlaySnapshot(DesignSceneFixtures.workspaceModel(), canvas: stage),
      size: stage, name: "palette_workspace_design.png", dir: dir)

    // 少数行（cap 未満）: 行リストが内容高でハグし、余白・スクロール余地が出ないことを見る（fieldVisible=false）。
    let hugModel = PaletteModel()
    hugModel.hint = "↵ 起動   → 詳細   esc 閉じる"
    hugModel.rows = [
      wsRow("claude", [("working", 2), ("waiting", 1)], "~/dev/claude"),
      wsRow("codex", [("done", 3)], "~/dev/codex"),
      wsRow("agy", [], "~/dev/agy"),
      wsRow("gemini（休眠）", [("dormant", 1)], "~/dev/gemini", dimmed: true),  // 件数 1 はアイコンのみ
    ]
    try writePNG(
      paletteSnapshot(hugModel, canvas: cardSize), size: cardSize, name: "palette_hug_few.png",
      dir: dir)

    // 多数行（cap 超過）: 行リスト高が capHeight で頭打ち＋内部スクロール＋選択追従を見る。
    // field あり/なし両方。tall キャンバスでカード全体（field＋リスト＋hint）が収まることも確認する。
    let tall = NSSize(width: 500, height: 600)
    try writePNG(
      paletteSnapshot(manyRowPalette(fieldVisible: true), canvas: tall), size: tall,
      name: "palette_cap_field.png", dir: dir)
    try writePNG(
      paletteSnapshot(manyRowPalette(fieldVisible: false), canvas: tall), size: tall,
      name: "palette_cap_nofield.png", dir: dir)

    try renderSettingsPaletteSnapshots(dir: dir, cardSize: cardSize)
  }

  /// cap 検証用の 18 行パレット（rollup 散らし・選択は下方で追従スクロールが要る位置）。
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
    model.selected = 14  // 下方選択 → onAppear の scrollTo が cap 内へ追従するか
    return model
  }

  /// WS切替行の snapshot 用 fixture（customContent 経由で本物の `WorkspaceSwitcherRow` を描く）。
  private func wsRow(
    _ name: String, _ rollup: [(state: String, count: Int)], _ path: String,
    dimmed: Bool = false
  ) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: name, dimmed: dimmed,
      customContent: AnyView(WorkspaceSwitcherRow(name: name, rollup: rollup, path: path)))
  }

  /// dark は `name` のまま、light は `<base>_light.png` で書く（doc どおり両 appearance を出力）。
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

  /// 出力先。既定は repo 内 `.preview/gallery`（gitignore 済・散らからない・コミットに混ざらない）。
  private func outputDir() -> URL {
    if let override = ProcessInfo.processInfo.environment["ORBE_GALLERY_DIR"] {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    return previewDir("gallery")
  }
}
