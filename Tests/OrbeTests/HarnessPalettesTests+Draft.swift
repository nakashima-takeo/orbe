import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトのモデルポップオーバー——CLI 既定と指定モデルの現在行、キャッシュ済み CLI の仮想行なし、
/// 候補外の指定モデルの現在行、実候補の明示指定、現在行が無いときの選択なし初期カーソル、同期確定——を守る。
///
/// 壊れると何が起きるか。ドラフトで CLI 既定に従っているのに指定モデルへ化ける、または候補外の指定モデルが
/// 一覧から消える。モデル未指定の CLI を選んで開いた直後の `Enter` で別 CLI のモデルへ誤って確定する。
extension HarnessPalettesTests {
  /// 未キャッシュ CLI は、モデル未指定なら既定行を現在とし、指定モデルなら指定行を現在として既定行は選び直せる。
  func testDraftUncachedCLIMarksDefaultOrSpecifiedCurrentRow() throws {
    let loc = LocalizationStore(language: .ja)
    let unspecified = draftStub(kind: .agy, model: nil).makePalette()
    let defaultRow = try XCTUnwrap(row(unspecified, "agy/default"))
    XCTAssertEqual(defaultRow.label, loc.string(.harnessModelPopoverDefaultModel))
    XCTAssertEqual(defaultRow.trailing, loc.string(.harnessModelPopoverUncached))
    XCTAssertTrue(defaultRow.isCurrent, "モデル未指定のドラフトは既定行を現在とする")
    XCTAssertEqual(defaultRow.action, .closeCurrent)
    XCTAssertNil(row(unspecified, "agy/current"), "モデル未指定では指定行を出さない")
    XCTAssertEqual(unspecified.selectedId, "agy/default")

    let specified = draftStub(kind: .agy, model: "gemini-3-pro").makePalette()
    let specifiedCurrent = try XCTUnwrap(row(specified, "agy/current"))
    XCTAssertTrue(specifiedCurrent.isCurrent)
    XCTAssertEqual(specifiedCurrent.label, "gemini-3-pro")
    XCTAssertEqual(specifiedCurrent.action, .closeCurrent)
    let specifiedDefault = try XCTUnwrap(row(specified, "agy/default"))
    XCTAssertFalse(specifiedDefault.isCurrent)
    XCTAssertEqual(
      specifiedDefault.action, .select(.init(kind: .agy, model: .cliDefault)),
      "指定モデルから CLI 既定へ戻せる")
    XCTAssertEqual(specified.selectedId, "agy/current")
  }

  /// キャッシュ済み CLI の実候補は、ライブと同じく明示指定として確定する。モデル未指定のキャッシュ済み CLI を
  /// 開いても仮想行は出さず、初期カーソルを置かない（`Enter` で何も確定しない）。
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

  /// 候補外の指定モデルは現在行として 1 行だけ出し、候補にあるモデルの指定はその候補行を現在とする。
  func testDraftSpecifiedModelOutsideOptionsGetsSingleCurrentRow() throws {
    let custom = draftStub(kind: .claude, model: "claude-custom-1").makePalette()
    XCTAssertEqual(row(custom, "claude/current")?.isCurrent, true)
    XCTAssertEqual(custom.content.rows.filter { $0.label == "custom-1" }.count, 1)
    XCTAssertEqual(custom.selectedId, "claude/current")

    let listed = draftStub(kind: .claude, model: "claude-sonnet-4-6").makePalette()
    XCTAssertNil(row(listed, "claude/current"), "候補にあるモデルは候補行を現在とする")
    XCTAssertEqual(row(listed, "claude/option/claude-sonnet-4-6")?.isCurrent, true)
  }

  /// ドラフトの確定は同期で完結し、切替中表示を挟まず同じターンで閉じる。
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

  // MARK: - Helpers

  private func draftStub(kind: HarnessAgentKind?, model: String?) -> HarnessModelTargetStub {
    let stub = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: kind, currentModel: model, modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: draftCatalog())
    stub.isDraft = true
    return stub
  }

  /// ドラフト用カタログ（親セッションが無いので現在の親 CLI は無し）。
  private func draftCatalog() -> HarnessModelCatalogSnapshot {
    HarnessModelCatalogSnapshot(
      entries: DesignSceneFixtures.harnessPreviewCatalog().entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus, resolvedOptions: $0.resolvedOptions,
          isCurrentRoot: false)
      })
  }
}
