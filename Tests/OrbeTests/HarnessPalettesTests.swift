import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 統合モデルポップオーバー（`HarnessModelPaletteModel`）と `sessions` ポップオーバー（`HarnessSessionsPaletteModel`）の
/// 全 3 CLI 横断の行構成・現在チェック・絞り込み（前方一致優先・`<cli> <語>` 指定・該当なし時の任意 ID）・
/// 未導入 CLI の設定誘導・入力欄の `←` 保護、および `s1` 根 DFS 先行順（兄弟 `seq` 昇順・孤立末尾・深さ上限 4）・
/// ID 錨追従・閲覧切替を守る。
///
/// 壊れると何が起きるか。別 CLI の候補が出ず親を切り替えられない、未キャッシュ CLI に任意 ID を渡せない、
/// 検索欄で `←` カーソル移動が奪われる、`sessions` で親子関係と深さが食い違いライブ更新で選択が飛ぶ。
@MainActor
final class HarnessPalettesTests: PaletteCardWindowTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func row(_ palette: HarnessModelPaletteModel, _ id: String) -> HarnessModelPopoverRow? {
    palette.content.rows.first { $0.id == id }
  }

  /// 全 3 CLI の節・現在チェックと初期選択・未キャッシュ CLI の「既定モデル」行と、
  /// 大小非区別の前方一致優先絞り込み（`.pointer` → `.keyboard`）・CLI 名一致・ライブ候補追従を守る。
  func testModelPopoverSectionsCurrentCheckDefaultsAndFiltering() throws {
    let loc = LocalizationStore(language: .ja)
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()

    XCTAssertEqual(palette.content.sections.map(\.kind), [.claude, .codex, .agy])
    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7", "初期選択は現在モデル行に置く")
    let current = try XCTUnwrap(row(palette, "claude/option/claude-opus-4-7"))
    XCTAssertTrue(current.isCurrent)
    XCTAssertEqual(current.action, .closeCurrent)
    XCTAssertEqual(
      row(palette, "codex/option/gpt-5.4")?.action,
      .select(.init(kind: .codex, model: .explicit("gpt-5.4"))))
    let agyDefault = try XCTUnwrap(row(palette, "agy/default"))
    XCTAssertEqual(agyDefault.label, loc.string(.harnessModelPopoverDefaultModel))
    XCTAssertEqual(agyDefault.trailing, loc.string(.harnessModelPopoverUncached))
    XCTAssertEqual(agyDefault.action, .select(.init(kind: .agy, model: .cliDefault)))

    palette.modality = .pointer
    palette.hover("codex/option/gpt-5.4")
    XCTAssertEqual(palette.selectedId, "codex/option/gpt-5.4")
    XCTAssertEqual(palette.modality, .pointer)
    palette.query = "SONNET"
    XCTAssertEqual(palette.content.rows.map(\.id), ["claude/option/claude-sonnet-4-6"])
    XCTAssertEqual(palette.selectedId, "claude/option/claude-sonnet-4-6")
    XCTAssertEqual(palette.modality, .keyboard, "絞り込みで先頭候補へ移り、キーボード操作へ戻す")

    // ライブ候補の追従と前方一致優先（部分一致の gpt-5.4-mini より前方一致の mini-codex を先に出す）。
    stub.options[.codex] = DesignSceneFixtures.harnessCatalogOptions(["gpt-5.4-mini", "mini-codex"])
    palette.sync()
    palette.query = "mini"
    XCTAssertEqual(
      palette.content.rows.map(\.id), ["codex/option/mini-codex", "codex/option/gpt-5.4-mini"])

    palette.query = "cod"
    XCTAssertEqual(palette.content.sections.map(\.kind), [.codex], "CLI 名の前方一致でその CLI の節を丸ごと出す")
    XCTAssertEqual(palette.content.rows.count, 2)
  }

  /// `<cli> <ID>` で未キャッシュ CLI へ任意 ID を指定でき、どの CLI にも一致しない妥当な語は未キャッシュ CLI への
  /// 任意 ID 行（初期選択なし）として出す。不正な語は案内だけを出し、未導入 CLI は設定画面へ誘導する。
  func testModelPopoverScopedCustomIdFallbackInvalidIdAndSetupRow() throws {
    let loc = LocalizationStore(language: .ja)
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }

    palette.query = "agy gemini-3-pro"
    XCTAssertEqual(palette.content.rows.map(\.id), ["agy/custom/gemini-3-pro"])
    XCTAssertEqual(palette.selectedId, "agy/custom/gemini-3-pro")
    XCTAssertEqual(
      palette.content.rows.first?.label,
      loc.format(.harnessModelPopoverStartCustom, "agy", "gemini-3-pro"))

    palette.query = "gemini-3-pro"
    XCTAssertEqual(palette.content.rows.map(\.id), ["agy/custom/gemini-3-pro"])
    XCTAssertNil(palette.selectedId, "どの候補にも一致しない語の任意 ID 行は初期選択に置かない")
    XCTAssertNil(palette.content.emptyMessage)
    palette.move(1)
    XCTAssertEqual(palette.selectedId, "agy/custom/gemini-3-pro", "矢印キーで任意 ID 行へ移れる")

    palette.query = "bad\u{202E}id"
    XCTAssertTrue(palette.content.rows.isEmpty)
    XCTAssertEqual(
      palette.content.emptyMessage, loc.format(.harnessModelPopoverInvalidModelId, "badid"))

    let noAgy = HarnessModelTargetStub(
      catalog: DesignSceneFixtures.harnessPreviewCatalog(agyAvailable: false))
    let setupPalette = noAgy.makePalette()
    setupPalette.onDismiss = { dismissed += 1 }
    let setup = try XCTUnwrap(setupPalette.content.rows.first { $0.kind == .agy })
    XCTAssertEqual(setup.id, "agy/setup")
    XCTAssertEqual(setup.label, loc.string(.harnessModelPopoverAdapterMissing))
    XCTAssertEqual(setup.trailing, loc.string(.harnessModelPopoverOpenSettings))
    setupPalette.tap("agy/setup")
    XCTAssertEqual(noAgy.openedSettings, [.agy], "未導入 CLI の行はアダプタ設定を開く")
    XCTAssertEqual(dismissed, 1)

    setupPalette.query = "zzz"
    XCTAssertEqual(
      setupPalette.content.emptyMessage, loc.string(.harnessModelPaletteNoMatch),
      "未キャッシュ CLI が無いときは任意 ID を出さず該当なしを案内する")
  }

  /// 実窓上の検索欄で `←` が入力欄のカーソル左移動として働き、`↓` は候補移動、`esc` は閉鎖になる。
  func testModelPopoverCardKeepsLeftArrowInFieldAndRoutesArrowsAndEscape() throws {
    let palette = HarnessModelTargetStub().makePalette()
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }
    let window = host(
      NSHostingView(
        rootView: HarnessModelPopoverCard(model: palette, maxHeight: 480)
          .frame(width: 400)
          .environment(\.localization, LocalizationStore(language: .ja))),
      size: NSSize(width: 420, height: 500))
    palette.focus()
    flush(window)
    awaitFieldFocus(window)

    let field = try XCTUnwrap(window.firstResponder as? NSTextView)
    palette.query = "sonnet"
    flush(window)
    field.setSelectedRange(NSRange(location: 6, length: 0))
    let leftArrow = String(UnicodeScalar(NSEvent.SpecialKey.leftArrow.rawValue)!)
    send(123, leftArrow, to: window)
    XCTAssertEqual(field.selectedRange().location, 5, "← は候補操作に奪われずキャレットを左へ動かす")

    palette.query = ""
    flush(window)
    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7")
    let downArrow = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    send(125, downArrow, to: window)
    XCTAssertEqual(palette.selectedId, "claude/option/claude-sonnet-4-6")
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissed, 1)
  }

  /// セッション一覧の行は深さ 4 までインデントを深め、それより深い行は 4 段で頭打ちにして役割名とモデルの幅を残す。
  func testSessionRowIndentStopsDeepeningBeyondFourLevels() {
    func rowWidth(depth: Int) -> CGFloat {
      let row = HarnessSessionsPaletteModel.Row(
        summary: HarnessStreamSessionSummary(
          id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "kit:reviewer",
          roleSource: .user, model: "m", state: .idle),
        depth: depth, isRoot: false, disambiguationId: nil, inquiryCount: 0, isCurrent: false)
      let host = NSHostingView(rootView: HarnessSessionPaletteRowView(row: row, isSelected: false))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.width
    }
    XCTAssertGreaterThan(rowWidth(depth: 4), rowWidth(depth: 3), "深さ 4 まではインデントが深まる")
    XCTAssertEqual(rowWidth(depth: HarnessSession.maxNestingDepth), rowWidth(depth: 4))
  }

  /// `sessions` ポップオーバーは `s1` 根 DFS 先行順（同一親兄弟 `seq` 昇順・孤立末尾 `seq` 昇順・
  /// 論理深さ）で並び、待ち件数・初期選択・ライブ更新時の ID 錨＆`.pointer` 維持・
  /// 錨消失時の直前位置クランプ・閲覧切替を守る。
  func testSessionsPaletteDfsPreorderSiblingSeqOrphansDepthClampAnchorAndSelection() {
    func summary(
      _ id: String, seq: Int, parent: String?, role: String? = nil,
      state: HarnessSessionState = .idle
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parent, role: role, roleSource: .user,
        model: "m", state: state)
    }
    let sessions = [
      summary("s8", seq: 8, parent: "missing"),
      summary("s3", seq: 3, parent: "s1", role: "review", state: .connecting),
      summary("s6", seq: 6, parent: "s5", role: "leaf-3"),
      summary("s1", seq: 1, parent: nil),
      summary("s7", seq: 7, parent: "s6", role: "leaf-4"),
      summary("s10", seq: 10, parent: "s7"),
      summary("s4", seq: 4, parent: "missing", state: .done),
      summary("s2", seq: 2, parent: "s1", role: "plan"),
      summary("s5", seq: 5, parent: "s2", role: "impl"),
    ]
    let inquiries = ["q1", "q2"].map { id in
      HarnessInquiry(
        id: id, sessionId: "s5",
        kind: .question(questions: [
          HarnessUserQuestion(question: id, header: "h", options: [], multiSelect: false)
        ]))
    }

    let palette = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: sessions, inquiries: inquiries, activeSessionId: "s5"))

    XCTAssertEqual(
      palette.rows.map(\.summary.id), ["s1", "s2", "s5", "s6", "s7", "s10", "s3", "s4", "s8"],
      "s1 根 DFS 先行順（兄弟 seq 昇順・孤立末尾 seq 昇順）で並ぶ")
    XCTAssertEqual(
      palette.rows.map(\.depth), [0, 1, 2, 3, 4, 5, 1, 0, 0],
      "親子関係と一致する論理深さになる")
    XCTAssertEqual(palette.rows[2].inquiryCount, 2)
    XCTAssertTrue(palette.rows[2].isCurrent)
    XCTAssertEqual(
      palette.rows.map(\.isRoot),
      [true, false, false, false, false, false, false, false, false])
    XCTAssertTrue(
      palette.rows.allSatisfy { $0.disambiguationId == nil },
      "役割重複が無い一覧では識別用 ID を添えない")
    XCTAssertEqual(palette.selectedId, "s5", "初期選択は現在閲覧中セッション s5")

    verifySessionsPaletteLiveUpdateClampAndActivate(
      palette: palette,
      baseSessions: sessions,
      extraSession: summary("s9", seq: 9, parent: "s2", role: "extra"),
      inquiries: inquiries)
  }

  /// 一覧内の非ルート同一役割が 2 件以上のときだけ識別用 ID を添え、単独役割・役割なし・ルートには添えない。
  /// 孤立ノードや制御文字除去後の役割衝突も対象とし、ライブ更新で重複が解消すると ID 併記を外す。
  /// ルート判定は `id == "s1"` に一貫させ、`parentId == nil` でも `id != "s1"` の孤立ノードは非ルートとして扱う。
  func testSessionsPaletteDuplicateRoleDisambiguationAndRootSelectionContract() {
    func summary(
      _ id: String, seq: Int, parent: String?, role: String? = nil
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parent, role: role, roleSource: .user,
        model: "claude-opus-4-7", state: .idle)
    }
    let sessions = [
      summary("s1", seq: 1, parent: nil, role: "plan"),
      summary("s2", seq: 2, parent: "s1", role: "reviewer"),
      summary("s3", seq: 3, parent: "s1", role: "rev\u{202E}iewer"),
      summary("s4", seq: 4, parent: "s1", role: "plan"),
      summary("s5", seq: 5, parent: "s1", role: nil),
      summary("s6", seq: 6, parent: "s1", role: nil),
      summary("root-alt", seq: 7, parent: nil, role: "orphan"),
      summary("s8", seq: 8, parent: "missing", role: "orphan"),
    ]
    let palette = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: sessions, inquiries: [], activeSessionId: "s2"))

    XCTAssertEqual(
      palette.rows.map(\.isRoot), [true, false, false, false, false, false, false, false])
    XCTAssertEqual(
      palette.rows.map(\.disambiguationId), [nil, "s2", "s3", nil, nil, nil, "root-alt", "s8"],
      "非ルートで無害化後に 2 件以上重複する役割（孤立ノード含む）だけに ID を添え、ルートの role や役割なし子は対象外")

    // ライブ更新で重複の片方が消えると残った行の識別用 ID も外れる。
    palette.update(
      snapshot: .init(
        sessions: sessions.filter { $0.id != "s3" && $0.id != "s8" }, inquiries: [],
        activeSessionId: "s2"))
    XCTAssertTrue(
      palette.rows.allSatisfy { $0.disambiguationId == nil },
      "ライブ更新で同一役割が 1 件へ減ったら識別用 ID を外す")

    var selectedTargets: [String?] = []
    palette.onSelectSession = { selectedTargets.append($0) }
    palette.tap("s1")
    palette.tap("root-alt")
    XCTAssertEqual(
      selectedTargets, [nil, "root-alt"],
      "s1 のみ親復帰の nil を渡し、非 s1 の孤立ノードは自身の ID を渡す")
  }

  private func verifySessionsPaletteLiveUpdateClampAndActivate(
    palette: HarnessSessionsPaletteModel,
    baseSessions: [HarnessStreamSessionSummary],
    extraSession: HarnessStreamSessionSummary,
    inquiries: [HarnessInquiry]
  ) {
    palette.modality = .pointer
    palette.hover("s3")
    let updated = baseSessions + [extraSession]
    palette.update(snapshot: .init(sessions: updated, inquiries: inquiries, activeSessionId: "s5"))
    XCTAssertEqual(palette.selectedId, "s3", "ライブ更新で上に行が増えても ID 錨で選択セッションを維持する")
    XCTAssertEqual(palette.modality, .pointer, "ライブ更新の復元では .pointer モダリティを奪わない")

    palette.jump(1)  // s8
    XCTAssertEqual(palette.selectedId, "s8")
    palette.update(
      snapshot: .init(
        sessions: updated.filter { $0.id != "s8" }, inquiries: inquiries, activeSessionId: "s5"))
    XCTAssertEqual(palette.selectedId, palette.rows.last?.summary.id, "選択錨が消えたら直前位置（末尾）へクランプする")

    var selectedTargets: [String?] = []
    var dismissed = 0
    palette.onSelectSession = { selectedTargets.append($0) }
    palette.onDismiss = { dismissed += 1 }
    palette.tap("s3")
    XCTAssertEqual(selectedTargets, ["s3"])
    XCTAssertEqual(dismissed, 1)

    palette.tap("s1")
    XCTAssertEqual(selectedTargets, ["s3", nil], "親 s1 選択時は nil を渡す")
    XCTAssertEqual(dismissed, 2)
  }
}
