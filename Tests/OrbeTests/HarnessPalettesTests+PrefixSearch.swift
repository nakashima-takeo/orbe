import Foundation
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testModelPopoverPrefixStrippingSharedSearchAndOriginalIdPreservation() throws {
    let claudeOptions = [
      HarnessModelCatalogOption(
        value: "my-opus-beta", displayName: "My Beta", displayValue: "my-opus-beta"),
      HarnessModelCatalogOption(
        value: "claude-opus-4-7", displayName: "Flagship", displayValue: "claude-opus-4-7"),
      HarnessModelCatalogOption(
        value: "claude-opus-4-6", displayName: "Previous", displayValue: "claude-opus-4-6"),
      HarnessModelCatalogOption(
        value: "claude-x1", displayName: "Experimental Turbo", displayValue: "claude-x1"),
    ]
    let agyOptions = [
      HarnessModelCatalogOption(
        value: "agy-flash", displayName: "Agy Flash", displayValue: "agy-flash"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-6", displayName: "Claude Sonnet", displayValue: "claude-sonnet-4-6"),
    ]
    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(),
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(source: .live, options: claudeOptions),
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, options: agyOptions),
      ],
      currentRootKind: .claude)
    let palette = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: .claude, currentModel: "claude-opus-4-7",
        modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: catalog
    ).makePalette()

    XCTAssertEqual(row(palette, "claude/option/claude-opus-4-7")?.label, "opus-4-7")
    XCTAssertEqual(row(palette, "claude/option/claude-opus-4-7")?.isCurrent, true)
    XCTAssertEqual(row(palette, "claude/option/claude-opus-4-6")?.label, "opus-4-6")
    XCTAssertEqual(
      row(palette, "claude/option/claude-opus-4-6")?.action,
      .select(.init(kind: .claude, model: .explicit("claude-opus-4-6"))))
    XCTAssertEqual(row(palette, "agy/option/agy-flash")?.label, "flash")
    XCTAssertEqual(
      row(palette, "agy/option/claude-sonnet-4-6")?.label, "claude-sonnet-4-6",
      "別 CLI 配下の接頭辞は除去しない")

    try verifySharedSearchOrderingAndCustomRow(palette: palette)
    verifyDraftCurrentModelPrefixSearch(claudeOptions: claudeOptions)
  }

  private func verifySharedSearchOrderingAndCustomRow(
    palette: HarnessModelPaletteModel
  ) throws {
    palette.query = "opus"
    XCTAssertEqual(
      palette.content.rows.map(\.id),
      [
        "claude/option/claude-opus-4-7",
        "claude/option/claude-opus-4-6",
        "claude/option/my-opus-beta",
      ],
      "除去後名称の前方一致を安定順序のまま部分一致より先頭に並べる")
    palette.query = "claude-opus"
    XCTAssertEqual(
      palette.content.rows.map(\.id),
      ["claude/option/claude-opus-4-7", "claude/option/claude-opus-4-6"], "原本 ID でも検索できる")
    palette.query = "turbo"
    XCTAssertEqual(
      palette.content.rows.map(\.id), ["claude/option/claude-x1"], "displayName でも検索できる")
    palette.query = "codex codex-custom-9"
    let customRow = try XCTUnwrap(row(palette, "codex/custom/codex-custom-9"))
    XCTAssertTrue(customRow.label.contains("codex-custom-9"), "任意 ID 指定行は原本モデル ID を保つ")
    XCTAssertEqual(
      customRow.action, .select(.init(kind: .codex, model: .explicit("codex-custom-9"))))
  }

  private func verifyDraftCurrentModelPrefixSearch(
    claudeOptions: [HarnessModelCatalogOption]
  ) {
    let draftCatalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(),
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: claudeOptions),
        .codex: .empty,
        .agy: .empty,
      ],
      currentRootKind: nil)
    let offList = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: .claude, currentModel: "claude-custom-1",
        modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: draftCatalog)
    offList.isDraft = true
    let offListPalette = offList.makePalette()
    XCTAssertEqual(row(offListPalette, "claude/current")?.label, "custom-1")
    offListPalette.query = "custom-1"
    XCTAssertEqual(offListPalette.content.rows.map(\.id), ["claude/current"])
    offListPalette.query = "claude-custom"
    XCTAssertEqual(offListPalette.content.rows.map(\.id), ["claude/current"])

    let uncached = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: .agy, currentModel: "agy-preview-1",
        modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: draftCatalog)
    uncached.isDraft = true
    let uncachedPalette = uncached.makePalette()
    XCTAssertEqual(row(uncachedPalette, "agy/current")?.label, "preview-1")
    uncachedPalette.query = "preview"
    XCTAssertEqual(uncachedPalette.content.rows.map(\.id), ["agy/current"])
    uncachedPalette.query = "agy-preview"
    XCTAssertEqual(uncachedPalette.content.rows.map(\.id), ["agy/current"])
  }
}
