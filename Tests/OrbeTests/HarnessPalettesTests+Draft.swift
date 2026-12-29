import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testDraftUncachedCLIMarksDefaultOrSpecifiedCurrentRow() throws {
    let loc = LocalizationStore(language: .ja)
    let unspecified = draftStub(kind: .agy, model: nil).makePalette()
    let defaultRow = try XCTUnwrap(row(unspecified, "agy/default"))
    XCTAssertEqual(defaultRow.label, loc.string(.harnessModelPopoverDefaultModel))
    XCTAssertEqual(defaultRow.trailing, loc.string(.harnessModelPopoverUncached))
    XCTAssertTrue(defaultRow.isCurrent, "モデル未指定のドラフトは既定行を現在とする")
    XCTAssertEqual(defaultRow.action, .confirmCurrent)
    XCTAssertNil(row(unspecified, "agy/current"), "モデル未指定では指定行を出さない")
    XCTAssertEqual(unspecified.selectedId, "agy/default")

    let specified = draftStub(kind: .agy, model: "gemini-3-pro").makePalette()
    let specifiedCurrent = try XCTUnwrap(row(specified, "agy/current"))
    XCTAssertTrue(specifiedCurrent.isCurrent)
    XCTAssertEqual(specifiedCurrent.label, "gemini-3-pro")
    XCTAssertEqual(specifiedCurrent.action, .confirmCurrent)
    let specifiedDefault = try XCTUnwrap(row(specified, "agy/default"))
    XCTAssertFalse(specifiedDefault.isCurrent)
    XCTAssertEqual(
      specifiedDefault.action, .select(.init(kind: .agy, model: .cliDefault)),
      "指定モデルから CLI 既定へ戻せる")
    XCTAssertEqual(specified.selectedId, "agy/current")
  }

  func testDraftCachedCLIWithoutModelOpensWithoutInitialSelection() throws {
    let stub = draftStub(kind: .codex, model: nil)
    let palette = stub.makePalette()
    XCTAssertFalse(
      palette.content.rows.contains { $0.kind == .codex && $0.isCurrent },
      "モデル未指定の CLI に仮想行を出さない")
    XCTAssertNil(palette.selectedId, "現在行が無いドラフトは選択なしで開く")
    palette.activate()
    XCTAssertTrue(stub.applied.isEmpty, "選択なしの Enter は何も確定しない")
    XCTAssertEqual(
      row(palette, "codex/option/gpt-5.4")?.action,
      .select(.init(kind: .codex, model: .explicit("gpt-5.4"))))

    palette.move(1)
    XCTAssertEqual(
      palette.selectedId, "claude/option/claude-opus-4-7", "↓ 1 回で先頭の選択可能な行へ着地する")

    let live = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: .codex, currentModel: nil, modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: draftCatalog())
    XCTAssertNotNil(live.makePalette().selectedId, "ライブは先頭候補へ初期カーソルを置く")
  }

  func testDraftSpecifiedModelOutsideOptionsGetsSingleCurrentRow() throws {
    let custom = draftStub(kind: .claude, model: "claude-custom-1").makePalette()
    XCTAssertEqual(row(custom, "claude/current")?.isCurrent, true)
    XCTAssertEqual(custom.content.rows.filter { $0.label == "custom-1" }.count, 1)
    XCTAssertEqual(custom.selectedId, "claude/current")

    let listed = draftStub(kind: .claude, model: "claude-sonnet-4-6").makePalette()
    XCTAssertNil(row(listed, "claude/current"), "候補にあるモデルは候補行を現在とする")
    XCTAssertEqual(row(listed, "claude/option/claude-sonnet-4-6")?.isCurrent, true)
  }

  func testDraftSelectionFollowsTheModelChosenAgainAndKeepsTheFilteredRow() throws {
    for (query, expected) in [
      ("", "codex/option/gpt-5.4"), ("opus", "claude/option/claude-opus-4-7"),
    ] {
      let stub = draftStub(kind: .claude, model: "claude-opus-4-7")
      let palette = stub.makePalette()
      palette.query = query
      XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7")

      stub.state = HarnessModelTargetState(
        currentKind: .codex, currentModel: "gpt-5.4", modelSwitchBlocker: nil,
        parentHandoffBlocker: nil)
      palette.sync()

      XCTAssertEqual(palette.selectedId, expected, query)
    }
  }

  func testDraftSelectionAppliesSynchronouslyAndDismisses() throws {
    let stub = draftStub(kind: .agy, model: nil)
    let palette = stub.makePalette()
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }
    palette.tap("claude/option/claude-sonnet-4-6")
    XCTAssertEqual(
      stub.applied, [.init(kind: .claude, model: .explicit("claude-sonnet-4-6"))])
    XCTAssertFalse(palette.isSubmitting, "同期確定は切替中表示を出さない")
    XCTAssertEqual(dismissed, 1, "確定と同じターンで閉じる")
  }

  private func draftStub(kind: HarnessAgentKind?, model: String?) -> HarnessModelTargetStub {
    let stub = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: kind, currentModel: model, modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: draftCatalog())
    stub.isDraft = true
    return stub
  }

  private func draftCatalog() -> HarnessModelCatalogSnapshot {
    HarnessModelCatalogSnapshot(
      entries: DesignSceneFixtures.harnessPreviewCatalog().entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus, resolvedOptions: $0.resolvedOptions,
          isCurrentRoot: false)
      })
  }
}
