import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `model` パレット（`HarnessModelPaletteModel`）と `sessions` パレット（`HarnessSessionsPaletteModel`）の
/// 候補絞り込み・現在 `●` 印・`fieldIsFilter == false` の `←` 保護・排他ブロック 5 種・実行時拒否の非閉鎖表示、
/// および `s1` 根 DFS 先行順（兄弟 `seq` 昇順・孤立末尾・深さ上限 3）・ID 錨追従・閲覧切替を守る。
///
/// 壊れると何が起きるか。`model` パレットの検索欄で `←` カーソル移動が不能になる。
/// ターン進行中や切替中にモデル切替が誤送信されるか、拒否エラーが見えないままパレットが閉じる。
/// `sessions` パレットで親子関係と深さインデントが食い違い、ライブ更新で選択行が飛ぶ。
@MainActor
final class HarnessPalettesTests: PaletteCardWindowTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// `model` パレットの絞り込み（先頭一致優先）・現在 `●`・5 種排他ブロック無効化・
  /// 同一モデル即閉鎖・実行時拒否エラー表示（パレット非閉鎖）・切替成功閉鎖を守る。
  func testModelPaletteFilteringCurrentMarkerBlockersSameModelAndRejectWithoutDismiss() throws {
    let choice = HarnessModelChoice(
      configId: "model",
      currentValue: "claude-sonnet-4-6",
      options: [
        HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6"),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
        HarnessACPSelectOption(value: "mini-sonnet", name: "Mini Sonnet"),
        HarnessACPSelectOption(value: "sonnet-fast", name: "Sonnet Fast"),
      ])
    let palette = HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(
        kind: .claude, currentModel: "claude-sonnet-4-6", choice: choice, blocker: nil),
      localization: LocalizationStore(language: .ja))

    XCTAssertTrue(palette.render.fieldVisible)
    XCTAssertFalse(palette.render.fieldIsFilter)
    XCTAssertEqual(palette.render.selected, 1, "初期選択は現在モデル行に置く")
    XCTAssertTrue(palette.render.rows[1].label.hasPrefix("● "), "現在モデルへ ● を付ける")
    XCTAssertTrue(palette.render.rows[0].label.hasPrefix("  "))

    // 絞り込み: 大文字混在クエリで先頭一致優先 → 部分一致（大小非区別）・index 0 リセット・一致 0 件案内。
    palette.render.inputModality = .pointer
    palette.render.hoverSelect(2)
    XCTAssertEqual(palette.render.selected, 2)
    XCTAssertEqual(palette.render.inputModality, .pointer)
    palette.render.query = "SONNET"
    palette.render.onQueryChange()
    XCTAssertEqual(
      palette.filteredOptions.map(\.value),
      ["sonnet-fast", "claude-sonnet-4-6", "mini-sonnet"],
      "大文字混在クエリでも大小非区別で先頭一致→部分一致順に並ぶ")
    XCTAssertEqual(palette.render.selected, 0, "クエリ変化時は先頭一致（index 0）へリセットする")
    XCTAssertEqual(palette.render.inputModality, .keyboard)
    palette.render.query = "zzz-none"
    palette.render.onQueryChange()
    XCTAssertTrue(palette.filteredOptions.isEmpty)
    XCTAssertEqual(palette.render.rows.count, 1)
    XCTAssertFalse(palette.render.rows[0].enabled)
    palette.render.query = ""
    palette.render.onQueryChange()

    // 排他ブロック 5 種・同一モデル即閉鎖・実行時拒否（非閉鎖）・成功閉鎖を検証する。
    verifyModelPaletteSubmissionAndBlockers(palette: palette, choice: choice)
  }

  private func verifyModelPaletteSubmissionAndBlockers(
    palette: HarnessModelPaletteModel,
    choice: HarnessModelChoice
  ) {
    var submitted: [String] = []
    var dismissed = 0
    palette.onSubmitModel = { target in
      submitted.append(target)
      return target == "claude-opus-4-6" ? .rejected("切替拒否") : .switched(target)
    }
    palette.onDismiss = { dismissed += 1 }
    var captions: Set<String> = []
    for blocker in [
      HarnessModelSwitchBlocker.closing, .switching, .approvalPolicySwitching, .notReady,
      .turnActive,
    ] {
      palette.update(
        snapshot: .init(
          kind: .claude, currentModel: "claude-sonnet-4-6", choice: choice, blocker: blocker))
      XCTAssertFalse(palette.render.caption.isEmpty, "blocker \(blocker) の理由を案内する")
      captions.insert(palette.render.caption)
      XCTAssertTrue(palette.render.rows.allSatisfy { !$0.enabled })
      palette.activate()
    }
    XCTAssertEqual(captions.count, 5, "排他ブロック 5 種が個別の理由文言を表示する")
    XCTAssertTrue(submitted.isEmpty)
    XCTAssertEqual(dismissed, 0)

    // ブロック解除 → 同一モデル選択は setModel を呼ばず即閉鎖。
    palette.update(
      snapshot: .init(
        kind: .claude, currentModel: "claude-sonnet-4-6", choice: choice, blocker: nil))
    palette.render.place(1)
    palette.activate()
    XCTAssertTrue(submitted.isEmpty, "同一モデル選択時は setModel を呼ばない")
    XCTAssertEqual(dismissed, 1)

    // 実行時拒否: パレットを閉じず先頭へ failure 行を表示する。
    palette.render.place(0)
    palette.activate()
    pumpMain(until: { palette.lastError == "切替拒否" }, "拒否エラーが反映される")
    XCTAssertEqual(dismissed, 1, "実行時拒否ではパレットを閉じない")
    XCTAssertTrue(palette.render.rows[0].failure)
    XCTAssertFalse(palette.render.rows[0].enabled)
    XCTAssertEqual(palette.render.rows[0].label, "切替拒否")

    // 成功時は onDismiss が呼ばれる（先頭にエラー行が 1 行あるため mini-sonnet は行 3）。
    palette.render.place(3)
    palette.activate()
    pumpMain(until: { dismissed == 2 }, "切替成功でパレットが閉じる")
    XCTAssertEqual(submitted, ["claude-opus-4-6", "mini-sonnet"])
  }

  /// 実 `PaletteCard` 窓上で `fieldIsFilter == false` により `←` キーが入力欄のカーソル左移動として機能する。
  func testModelPaletteCardPreservesLeftArrowCursorMovementWithFieldIsFilterFalse() throws {
    let palette = DesignSceneFixtures.harnessModelPaletteModel(withError: false)
    let window = mount(palette.render)
    palette.focus()
    flush(window)
    awaitFieldFocus(window)

    let field = try XCTUnwrap(window.firstResponder as? NSTextView)
    palette.render.query = "sonnet"
    flush(window)
    field.setSelectedRange(NSRange(location: 6, length: 0))

    let leftArrow = String(UnicodeScalar(NSEvent.SpecialKey.leftArrow.rawValue)!)
    send(123, leftArrow, to: window)
    XCTAssertEqual(
      field.selectedRange().location, 5,
      "fieldIsFilter == false により ← が戻る動作に奪われずキャレットが左移動する")
  }

  /// `sessions` パレットは `s1` 根 DFS 先行順（同一親兄弟 `seq` 昇順・孤立末尾 `seq` 昇順・
  /// 深さ上限 3 クランプ）で並び、`dimmed: isSuspended`・待ち件数・初期選択・
  /// ライブ更新時の ID 錨＆`.pointer` 維持・錨消失クランプ・閲覧切替を守る。
  func testSessionsPaletteDfsPreorderSiblingSeqOrphansDepthClampAnchorAndSelection() {
    func summary(
      _ id: String, seq: Int, parent: String?, role: String? = nil,
      state: HarnessSessionState = .idle, connected: Bool = true
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parent, role: role, roleSource: .user,
        model: "m", state: state, isConnected: connected)
    }
    let sessions = [
      summary("s8", seq: 8, parent: "missing"),
      summary("s3", seq: 3, parent: "s1", role: "review", state: .connecting, connected: false),
      summary("s6", seq: 6, parent: "s5", role: "leaf-3"),
      summary("s1", seq: 1, parent: nil),
      summary("s7", seq: 7, parent: "s6", role: "leaf-4"),
      summary("s4", seq: 4, parent: "missing", state: .done, connected: false),
      summary("s2", seq: 2, parent: "s1", role: "plan"),
      summary("s5", seq: 5, parent: "s2", role: "impl"),
    ]
    let inquiries = [
      HarnessInquiry(
        id: "q1", sessionId: "s5",
        kind: .question(questions: [
          HarnessUserQuestion(question: "q", header: "h", options: [], multiSelect: false)
        ])),
      HarnessInquiry(
        id: "q2", sessionId: "s5",
        kind: .question(questions: [
          HarnessUserQuestion(question: "q2", header: "h2", options: [], multiSelect: false)
        ])),
    ]

    let palette = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: sessions, inquiries: inquiries, activeSessionId: "s5"),
      localization: LocalizationStore(language: .ja))

    XCTAssertEqual(
      palette.rows.map(\.summary.id), ["s1", "s2", "s5", "s6", "s7", "s3", "s4", "s8"],
      "s1 根 DFS 先行順（兄弟 seq 昇順・孤立末尾 seq 昇順）で並ぶ")
    XCTAssertEqual(
      palette.rows.map(\.depth), [0, 1, 2, 3, 3, 1, 0, 0],
      "親子関係と一致する深さになり、深さ 4 以上は 3 へクランプする")
    XCTAssertFalse(palette.render.rows[0].dimmed, "接続中 s1 は非休止（dimmed == false）")
    XCTAssertFalse(
      palette.render.rows[5].dimmed, "未接続 .connecting の s3 は非休止（dimmed == false）")
    XCTAssertTrue(palette.render.rows[6].dimmed, "未接続 .done の s4 は休止（dimmed == true）")
    XCTAssertEqual(palette.rows[2].inquiryCount, 2)
    XCTAssertTrue(palette.rows[2].isCurrent)
    XCTAssertEqual(palette.render.selected, 2, "初期選択は現在閲覧中セッション s5")

    verifySessionsPaletteLiveUpdateClampAndActivate(
      palette: palette,
      baseSessions: sessions,
      extraSession: summary("s9", seq: 9, parent: "s2", role: "extra"),
      inquiries: inquiries)
  }

  private func verifySessionsPaletteLiveUpdateClampAndActivate(
    palette: HarnessSessionsPaletteModel,
    baseSessions: [HarnessStreamSessionSummary],
    extraSession: HarnessStreamSessionSummary,
    inquiries: [HarnessInquiry]
  ) {
    // ライブ更新で上に行が増えても ID 錨と .pointer モダリティを維持し、錨消失時は末尾へクランプする。
    palette.render.inputModality = .pointer
    palette.render.hoverSelect(5)  // s3
    let updated = baseSessions + [extraSession]
    palette.update(snapshot: .init(sessions: updated, inquiries: inquiries, activeSessionId: "s5"))
    XCTAssertEqual(
      palette.rows[palette.render.selected].summary.id, "s3",
      "ライブ更新で上に行が増えても ID 錨で選択セッションを維持する")
    XCTAssertEqual(
      palette.render.inputModality, .pointer, "ライブ更新の復元では .pointer モダリティを奪わない")

    palette.render.place(palette.rows.count - 1)  // s8
    palette.update(
      snapshot: .init(
        sessions: updated.filter { $0.id != "s8" }, inquiries: inquiries, activeSessionId: "s5"))
    XCTAssertEqual(palette.render.selected, palette.rows.count - 1, "選択錨が消えたら末尾へクランプする")

    // activate: 子は sessionId、親 s1 は nil を渡し自動閉鎖する。
    var selectedTargets: [String?] = []
    var dismissed = 0
    palette.onSelectSession = { selectedTargets.append($0) }
    palette.onDismiss = { dismissed += 1 }
    let s3Index = palette.rows.firstIndex { $0.summary.id == "s3" } ?? 0
    palette.render.place(s3Index)
    palette.activate()
    XCTAssertEqual(selectedTargets, ["s3"])
    XCTAssertEqual(dismissed, 1)

    palette.render.place(0)  // s1
    palette.activate()
    XCTAssertEqual(selectedTargets, ["s3", nil], "親 s1 選択時は nil を渡す")
    XCTAssertEqual(dismissed, 2)
  }
}
