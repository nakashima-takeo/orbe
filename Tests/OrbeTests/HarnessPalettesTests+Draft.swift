import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 0 ターン目ドラフトのモデルポップオーバー——明示／暗黙モデルの現在行、キャッシュ済み CLI の仮想行なし、
/// 候補外の既定モデルと明示モデルの重複排除、実候補の明示指定、現在行が無いときの選択なし初期カーソル、
/// 同期確定——を守る。
///
/// 壊れると何が起きるか。ドラフトで既定モデルに従っているのに明示指定へ化ける、または候補外の明示モデルが
/// 一覧から消える。既定未設定の CLI を選んで開いた直後の `Enter` で別 CLI のモデルへ誤って確定する。
extension HarnessPalettesTests {
  /// 未キャッシュ CLI は、暗黙の既定モデルなら既定行を現在とし、明示モデルなら明示行を現在として既定行は選び直せる。
  func testDraftUncachedCLIMarksImplicitDefaultOrExplicitCurrentRow() throws {
    let implicit = draftStub(kind: .agy, model: nil, isExplicit: false).makePalette()
    let implicitDefault = try XCTUnwrap(row(implicit, "agy/default"))
    XCTAssertTrue(implicitDefault.isCurrent, "既定モデルに従うドラフトは既定行を現在とする")
    XCTAssertEqual(implicitDefault.action, .closeCurrent)
    XCTAssertNil(row(implicit, "agy/current"), "暗黙の既定では明示行を出さない")
    XCTAssertEqual(implicit.selectedId, "agy/default")

    let explicit = draftStub(kind: .agy, model: "gemini-3-pro", isExplicit: true).makePalette()
    let explicitCurrent = try XCTUnwrap(row(explicit, "agy/current"))
    XCTAssertTrue(explicitCurrent.isCurrent)
    XCTAssertEqual(explicitCurrent.label, "gemini-3-pro")
    XCTAssertEqual(explicitCurrent.action, .closeCurrent)
    let explicitDefault = try XCTUnwrap(row(explicit, "agy/default"))
    XCTAssertFalse(explicitDefault.isCurrent)
    XCTAssertEqual(
      explicitDefault.action, .select(.init(kind: .agy, model: .defaultModel(nil))),
      "明示モデルから既定モデルへ戻せる")
    XCTAssertEqual(explicit.selectedId, "agy/current")
  }

  /// キャッシュ済み CLI の実候補は、ライブと同じく明示指定として確定する。既定モデル未設定のキャッシュ済み CLI を
  /// 暗黙選択中に開いても仮想行は出さず、初期カーソルを置かない（`Enter` で何も確定しない）。
  func testDraftCachedCLIWithoutDefaultOpensWithoutInitialSelection() throws {
    let stub = draftStub(kind: .codex, model: nil, isExplicit: false)
    let palette = stub.makePalette()
    XCTAssertFalse(
      palette.content.rows.contains { $0.kind == .codex && $0.isCurrent }, "既定未設定の CLI に仮想行を出さない")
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
    XCTAssertNotNil(live.makePalette().selectedId, "ライブは従来どおり先頭候補へ初期カーソルを置く")
  }

  /// 候補外の既定モデル（設定由来）は、暗黙なら既定行を現在とし、同じ ID の明示指定は 1 行へまとめ、
  /// 異なる ID の明示指定とは別行で並べる（既定行は既定モデルとして適用する）。
  func testDraftCustomDefaultAndExplicitCurrentAreDeduplicated() throws {
    let catalog = draftCatalog(claudeDefault: "claude-custom-1")

    let implicit = draftStub(
      kind: .claude, model: "claude-custom-1", isExplicit: false, catalog: catalog
    ).makePalette()
    XCTAssertEqual(row(implicit, "claude/default")?.isCurrent, true)
    XCTAssertNil(row(implicit, "claude/current"))

    let merged = draftStub(
      kind: .claude, model: "claude-custom-1", isExplicit: true, catalog: catalog
    ).makePalette()
    XCTAssertEqual(row(merged, "claude/default")?.isCurrent, true, "同じ ID の既定と明示は 1 行へまとめる")
    XCTAssertNil(row(merged, "claude/current"))
    XCTAssertEqual(merged.content.rows.filter { $0.label == "claude-custom-1" }.count, 1)

    let separate = draftStub(
      kind: .claude, model: "claude-custom-2", isExplicit: true, catalog: catalog
    ).makePalette()
    XCTAssertEqual(row(separate, "claude/current")?.isCurrent, true)
    let customDefault = try XCTUnwrap(row(separate, "claude/default"))
    XCTAssertFalse(customDefault.isCurrent)
    XCTAssertEqual(
      customDefault.action,
      .select(.init(kind: .claude, model: .defaultModel("claude-custom-1"))),
      "候補外の既定行は既定モデルとして適用する")
  }

  /// ドラフトの確定は同期で完結し、切替中表示を挟まず同じターンで閉じる。
  func testDraftSelectionAppliesSynchronouslyAndDismisses() throws {
    let stub = draftStub(kind: .agy, model: nil, isExplicit: false)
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

  private func draftStub(
    kind: HarnessAgentKind?,
    model: String?,
    isExplicit: Bool,
    catalog: HarnessModelCatalogSnapshot? = nil
  ) -> HarnessModelTargetStub {
    let stub = HarnessModelTargetStub(
      state: HarnessModelTargetState(
        currentKind: kind, currentModel: model, currentModelIsExplicit: isExplicit,
        modelSwitchBlocker: nil, parentHandoffBlocker: nil),
      catalog: catalog ?? draftCatalog())
    stub.isDraft = true
    return stub
  }

  /// ドラフト用カタログ（親セッションが無いので現在の親 CLI は無し）。
  private func draftCatalog(claudeDefault: String = "claude-opus-4-7")
    -> HarnessModelCatalogSnapshot
  {
    let base = DesignSceneFixtures.harnessPreviewCatalog()
    return HarnessModelCatalogSnapshot(
      entries: base.entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus, resolvedOptions: $0.resolvedOptions,
          defaultModel: $0.kind == .claude ? claudeDefault : $0.defaultModel,
          isDefaultAgent: $0.isDefaultAgent, isCurrentRoot: false)
      },
      configuredDefaultAgent: base.configuredDefaultAgent,
      resolvedDefaultAgent: base.resolvedDefaultAgent)
  }
}
