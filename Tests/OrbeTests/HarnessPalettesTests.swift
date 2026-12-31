import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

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

  func testModelPopoverSectionsCurrentCheckDefaultsAndFiltering() throws {
    let loc = LocalizationStore(language: .ja)
    let stub = HarnessModelTargetStub()
    let palette = stub.makePalette()

    XCTAssertEqual(palette.content.sections.map(\.kind), [.claude, .codex, .agy])
    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7", "初期選択は現在モデル行に置く")
    let current = try XCTUnwrap(row(palette, "claude/option/claude-opus-4-7"))
    XCTAssertTrue(current.isCurrent)
    XCTAssertEqual(current.action, .confirmCurrent)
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

    stub.options[.codex] = DesignSceneFixtures.harnessCatalogOptions(["gpt-5.4-mini", "mini-codex"])
    palette.sync()
    palette.query = "mini"
    XCTAssertEqual(
      palette.content.rows.map(\.id), ["codex/option/mini-codex", "codex/option/gpt-5.4-mini"])

    palette.query = "cod"
    XCTAssertEqual(palette.content.sections.map(\.kind), [.codex], "CLI 名の前方一致でその CLI の節を丸ごと出す")
    XCTAssertEqual(palette.content.rows.count, 2)
  }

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

  func testSessionRowIndentStopsDeepeningBeyondFourLevels() {
    func rowWidth(depth: Int) -> CGFloat {
      let row = HarnessSessionsPaletteModel.Row(
        summary: HarnessStreamSessionSummary(
          id: "s2", seq: 2, kind: .claude, parentId: "s1", agent: "kit:reviewer",
          agentSource: .user, model: "m", state: .idle),
        depth: depth, isRoot: false, disambiguationId: nil, inquiryCount: 0, isCurrent: false)
      let host = NSHostingView(rootView: HarnessSessionPaletteRowView(row: row, isSelected: false))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.width
    }
    XCTAssertGreaterThan(rowWidth(depth: 4), rowWidth(depth: 3), "深さ 4 まではインデントが深まる")
    XCTAssertEqual(rowWidth(depth: HarnessSession.maxNestingDepth), rowWidth(depth: 4))
  }

  func testSessionsPaletteDfsPreorderSiblingSeqOrphansDepthClampAnchorAndSelection() {
    func summary(
      _ id: String, seq: Int, parent: String?, agent: String? = nil,
      state: HarnessSessionState = .idle
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parent, agent: agent, agentSource: .user,
        model: "m", state: state)
    }
    let sessions = [
      summary("s8", seq: 8, parent: "missing"),
      summary("s3", seq: 3, parent: "s1", agent: "review", state: .connecting),
      summary("s6", seq: 6, parent: "s5", agent: "leaf-3"),
      summary("s1", seq: 1, parent: nil),
      summary("s7", seq: 7, parent: "s6", agent: "leaf-4"),
      summary("s10", seq: 10, parent: "s7"),
      summary("s4", seq: 4, parent: "missing", state: .done),
      summary("s2", seq: 2, parent: "s1", agent: "plan"),
      summary("s5", seq: 5, parent: "s2", agent: "impl"),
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
      "エージェント重複が無い一覧では識別用 ID を添えない")
    XCTAssertEqual(palette.selectedId, "s5", "初期選択は現在閲覧中セッション s5")

    verifySessionsPaletteLiveUpdateClampAndActivate(
      palette: palette,
      baseSessions: sessions,
      extraSession: summary("s9", seq: 9, parent: "s2", agent: "extra"),
      inquiries: inquiries)
  }

  func testSessionsPaletteDuplicateAgentDisambiguationAndRootSelectionContract() {
    func summary(
      _ id: String, seq: Int, parent: String?, agent: String? = nil
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parent, agent: agent, agentSource: .user,
        model: "claude-opus-4-7", state: .idle)
    }
    let sessions = [
      summary("s1", seq: 1, parent: nil, agent: "plan"),
      summary("s2", seq: 2, parent: "s1", agent: "reviewer"),
      summary("s3", seq: 3, parent: "s1", agent: "rev\u{202E}iewer"),
      summary("s4", seq: 4, parent: "s1", agent: "plan"),
      summary("s5", seq: 5, parent: "s1", agent: nil),
      summary("s6", seq: 6, parent: "s1", agent: nil),
      summary("root-alt", seq: 7, parent: nil, agent: "orphan"),
      summary("s8", seq: 8, parent: "missing", agent: "orphan"),
    ]
    let palette = HarnessSessionsPaletteModel(
      workspaceId: UUID(), tabId: 1,
      snapshot: .init(sessions: sessions, inquiries: [], activeSessionId: "s2"))

    XCTAssertEqual(
      palette.rows.map(\.isRoot), [true, false, false, false, false, false, false, false])
    XCTAssertEqual(
      palette.rows.map(\.disambiguationId), [nil, "s2", "s3", nil, nil, nil, "root-alt", "s8"],
      "非ルートで無害化後に 2 件以上重複するエージェント（孤立ノード含む）だけに ID を添え、ルートの agent やエージェント指定のない子は対象外")

    palette.update(
      snapshot: .init(
        sessions: sessions.filter { $0.id != "s3" && $0.id != "s8" }, inquiries: [],
        activeSessionId: "s2"))
    XCTAssertTrue(
      palette.rows.allSatisfy { $0.disambiguationId == nil },
      "ライブ更新で同一エージェントが 1 件へ減ったら識別用 ID を外す")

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

    palette.jump(1)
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
