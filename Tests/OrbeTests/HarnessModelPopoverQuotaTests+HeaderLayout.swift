import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// モデルポップオーバー見出し（`HarnessModelPopoverSectionHeader`）の `ViewThatFits` 自動縮退・
/// CLI 名とボタンの非押し潰れ・非重なり実測、および見出しボタン押下による取得／再取得起動を守る。
///
/// 壊れると何が起きるか。狭幅や英語長文のブロック理由・両窓上限使用率と見出し `取得` が衝突したとき、
/// CLI 名が折り返されたりボタンが右端へ押し潰されて重なったりする。見出しボタンから候補を取得できない。
extension HarnessModelPopoverQuotaTests {
  /// 標準幅 `356pt` でラベル付き `取得` が並び押下で取得・取得中無効化・再取得が動くこと、
  /// ブロック理由併存および狭幅 `220pt`（日本語／英語長文）で `ViewThatFits` がアイコンへ自動縮退し、
  /// CLI 名とボタンが押し潰れず物理的に重ならないことを実測する。
  func testSectionHeaderViewThatFitsDegradesCleanlyAndTriggersFetchActions() throws {
    enableSwiftUIAccessibility()
    let scene = HarnessModelFetchScene()
    let palette = try XCTUnwrap(scene.palette)

    // 1. 標準幅 356pt（日本語・通常使用率）: `取得` ラベル付きで並び、ボタン押下で取得と再取得が動く。
    let wideMetrics = try measureWideHeaderAndVerifyFetchPress(scene: scene, palette: palette)

    // 2. ブロック理由なし・両窓上限使用率＋狭幅 220pt: アイコン縮退＋メタ省略で CLI 名・ボタンを保護。
    scene.clearOptions(for: .codex)
    let exhaustedPalette = makeExhaustedUsageUncachedCodexPalette()
    try verifyHeaderGeometry(
      palette: exhaustedPalette,
      spec: .init(language: .ja, width: 220, expectCompact: true, context: "220pt 両窓上限使用率"),
      wide: wideMetrics)

    // 3. ブロック理由併存＋幅 356pt（英語長文）: 収まる幅ではラベル付きのまま非重複・非押し潰れで並ぶ。
    scene.parentHandoffBlocker = .pendingInquiries
    let blockedEnPalette = scene.makePalette(language: .en)
    try verifyHeaderGeometry(
      palette: blockedEnPalette,
      spec: .init(language: .en, width: 356, expectCompact: false, context: "356pt 英語ブロック理由併存"),
      wide: wideMetrics)

    // 4. 狭幅 220pt（日本語・ブロック理由併存）と 200pt（衝突幅）: 収まる幅はラベル維持、衝突幅はアイコン縮退。
    palette.sync()
    try verifyHeaderGeometry(
      palette: palette,
      spec: .init(language: .ja, width: 220, expectCompact: false, context: "220pt 日本語ブロック理由併存"),
      wide: wideMetrics)
    try verifyHeaderGeometry(
      palette: palette,
      spec: .init(language: .ja, width: 200, expectCompact: true, context: "200pt 日本語ブロック理由衝突"),
      wide: wideMetrics)

    // 5. 狭幅 220pt（英語・長いブロック理由）: メタ末尾省略＋アイコン縮退で CLI 名とボタンを絶対保護。
    try verifyHeaderGeometry(
      palette: blockedEnPalette,
      spec: .init(language: .en, width: 220, expectCompact: true, context: "220pt 英語長文ブロック理由"),
      wide: wideMetrics)
  }

  private struct HeaderWideMetrics {
    let cliWidth: CGFloat
    let fetchButtonWidth: CGFloat
  }

  private func measureWideHeaderAndVerifyFetchPress(
    scene: HarnessModelFetchScene,
    palette: HarnessModelPaletteModel
  ) throws -> HeaderWideMetrics {
    let window = mountCard(palette: palette, language: .ja, width: 356)
    defer { window.contentView = nil }

    let fetchLabel = L10n.string(.harnessModelPopoverFetchModels, .ja)
    let fetchingLabel = L10n.string(.harnessModelPopoverFetchingModels, .ja)
    let refetchLabel = L10n.string(.harnessModelPopoverRefetchModels, .ja)

    let nodes = try accessibilityNodes(in: window)
    let cliNode = try XCTUnwrap(findStaticText("codex", in: nodes), "codex 見出しテキストが見つかる")
    let fetchButton = try XCTUnwrap(findButton(titled: fetchLabel, in: nodes), "取得ボタンが見つかる")
    assertHeaderRowClean(
      cliNode: cliNode, buttonNode: fetchButton, in: nodes, window: window, context: "356pt 通常幅")

    // 見出し `取得` ボタン押下で force: false の取得が始まり、取得中は無効化される。
    let gate = AsyncGate()
    let fetched = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5.4",
      options: [HarnessACPSelectOption(value: "gpt-5.4", name: "gpt-5.4")])
    scene.provider.gates.set([gate])
    scene.provider.outcomes.set([.codex: .fetched(choice: fetched, origin: .acp)])

    XCTAssertTrue(fetchButton.performPress())
    pumpMain(until: { scene.probeStore.status(for: .codex) == .fetching })
    flush(window)
    let fetchingNodes = try accessibilityNodes(in: window)
    let fetchingButton = try XCTUnwrap(
      findButton(titled: fetchingLabel, in: fetchingNodes), "取得中は取得中ラベルへ切り替わる")
    _ = fetchingButton.performPress()
    XCTAssertEqual(scene.provider.calls.get().map(\.kind), [.codex], "取得中のボタン再押下で重複起動しない")

    gate.release()
    pumpMain(until: { scene.probeStore.cacheRevision > 0 })
    flush(window)

    // キャッシュ済み agy の見出し再取得ボタン押下で force: true の再取得が走る。
    let afterNodes = try accessibilityNodes(in: window)
    let refetchButtons = afterNodes.filter {
      $0.role == .button && ($0.label == refetchLabel || $0.title == refetchLabel)
    }
    let agyRefetch = try XCTUnwrap(refetchButtons.last, "キャッシュ済み CLI の再取得ボタンが見つかる")
    XCTAssertTrue(agyRefetch.performPress())
    pumpMain(until: { scene.provider.calls.get().contains { $0.kind == .agy } })

    return HeaderWideMetrics(
      cliWidth: cliNode.frame.width, fetchButtonWidth: fetchButton.frame.width)
  }

  private func makeExhaustedUsageUncachedCodexPalette() -> HarnessModelPaletteModel {
    let now = DesignSceneFixtures.designOpenedAt
    let fiveHour = HarnessQuotaWindow(
      usedFraction: 1.0, resetsAt: now.addingTimeInterval(3 * 3_600 + 59 * 60), status: .exceeded)
    let weekly = HarnessQuotaWindow(
      usedFraction: 1.0, resetsAt: now.addingTimeInterval(6 * 86_400 + 23 * 3_600),
      status: .exceeded)
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([
      .codex: .loaded(
        pools: [
          HarnessQuotaPool(
            id: HarnessQuotaPool.codexBasePoolId, label: nil, fiveHour: fiveHour, weekly: weekly)
        ],
        overage: nil)
    ])
    let usageStore = HarnessUsageStore(provider: provider)
    usageStore.now = { now }
    let task = usageStore.refresh(kinds: [.codex], force: true)
    HarnessEngineTestSupport.awaitMainVoid { await task.value }
    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.codex]),
      resolvedOptions: [.claude: .empty, .codex: .empty, .agy: .empty])
    let target = HarnessModelPaletteTarget(
      readState: {
        HarnessModelTargetState(
          currentKind: .codex, currentModel: nil, modelSwitchBlocker: nil,
          parentHandoffBlocker: nil)
      },
      initialCatalog: catalog, refreshCatalog: { catalog },
      applySelection: .sync { .switched(kind: $0.kind, model: nil) },
      openAdapterSettings: { _ in }, usageStore: usageStore, modelProbeStore: nil,
      previewNow: now, isDraft: true)
    return HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: .ja))!
  }

  private struct HeaderGeometrySpec {
    let language: Language
    let width: CGFloat
    let expectCompact: Bool
    let context: String
  }

  private func verifyHeaderGeometry(
    palette: HarnessModelPaletteModel,
    spec: HeaderGeometrySpec,
    wide: HeaderWideMetrics
  ) throws {
    let window = mountCard(palette: palette, language: spec.language, width: spec.width)
    defer { window.contentView = nil }

    let nodes = try accessibilityNodes(in: window)
    let cliNode = try XCTUnwrap(findStaticText("codex", in: nodes), "\(spec.context): codex が見つかる")
    let fetchLabel = L10n.string(.harnessModelPopoverFetchModels, spec.language)
    let fetchButton = try XCTUnwrap(
      findButton(titled: fetchLabel, in: nodes), "\(spec.context): 取得ボタンが見つかる")

    XCTAssertEqual(
      cliNode.frame.width, wide.cliWidth, accuracy: 1.5, "\(spec.context): CLI 名が押し潰れず全幅を保つ")
    if spec.expectCompact {
      XCTAssertLessThan(
        fetchButton.frame.width, wide.fetchButtonWidth - 8,
        "\(spec.context): ViewThatFits によりラベル付きからアイコン表示へ縮退する")
      XCTAssertGreaterThanOrEqual(
        fetchButton.frame.width, 10, "\(spec.context): アイコンボタンが押し潰れない")
    } else {
      XCTAssertGreaterThanOrEqual(
        fetchButton.frame.width, wide.fetchButtonWidth - 1.5,
        "\(spec.context): 収まる幅では不要にアイコンへ縮退しない")
    }
    assertHeaderRowClean(
      cliNode: cliNode, buttonNode: fetchButton, in: nodes, window: window, context: spec.context)
  }

  private func mountCard(
    palette: HarnessModelPaletteModel, language: Language, width: CGFloat
  ) -> NSWindow {
    let view = HarnessModelPopoverCard(model: palette, maxHeight: 420)
      .frame(width: width)
      .environment(\.localization, LocalizationStore(language: language))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    let hosting = NSHostingView(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 460),
      styleMask: [.borderless], backing: .buffered, defer: false)
    hosting.frame = NSRect(x: 0, y: 0, width: width, height: 460)
    window.contentView = hosting
    placeOffscreen(window)
    flush(window)
    return window
  }

  private func findStaticText(_ text: String, in nodes: [AXNode]) -> AXNode? {
    nodes.first {
      $0.role == .staticText && !($0.raw is NSTextView)
        && ($0.stringValue == text || $0.title == text)
    }
  }

  private func assertHeaderRowClean(
    cliNode: AXNode,
    buttonNode: AXNode,
    in nodes: [AXNode],
    window: NSWindow,
    context: String
  ) {
    let bounds = window.frame
    let rowFrames: [NSRect] = nodes.compactMap { node in
      guard node.role == .staticText || node.role == .button, !(node.raw is NSTextView) else {
        return nil
      }
      let frame = node.frame
      guard frame.width > 0, frame.height > 0, abs(frame.midY - cliNode.frame.midY) <= 4 else {
        return nil
      }
      // ボタン内の重複テキストノードを除外してボタン枠そのものと突き合わせる。
      if node.role == .staticText, buttonNode.frame.contains(frame) { return nil }
      return frame
    }
    XCTAssertGreaterThanOrEqual(rowFrames.count, 2, "\(context): 見出しに CLI 名とボタンが揃う")
    for (idx, frame) in rowFrames.enumerated() {
      XCTAssertGreaterThanOrEqual(frame.minX, bounds.minX - 0.5, "\(context): 要素 \(idx) が左端内")
      XCTAssertLessThanOrEqual(frame.maxX, bounds.maxX + 0.5, "\(context): 要素 \(idx) が右端内")
    }
    XCTAssertLessThanOrEqual(
      cliNode.frame.maxX, buttonNode.frame.minX + 0.5, "\(context): CLI 名はボタンの左にある")
    for i in rowFrames.indices {
      for j in (i + 1)..<rowFrames.count {
        let overlap = rowFrames[i].intersection(rowFrames[j])
        let area = overlap.isNull ? 0 : max(0, overlap.width) * max(0, overlap.height)
        XCTAssertEqual(area, 0, accuracy: 0.5, "\(context): 見出し要素 \(i) と \(j) が物理的に重ならない")
      }
    }
  }
}
