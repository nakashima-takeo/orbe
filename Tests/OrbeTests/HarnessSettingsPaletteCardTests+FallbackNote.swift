import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

private enum Key {
  static let enter: UInt16 = 36
  static let tab: UInt16 = 48
  static let backspace: UInt16 = 51
  static let escape: UInt16 = 53
  static let right: UInt16 = 124
}

/// 用途メモの編集。落ちると、メモを保存できないか、別の候補のメモや候補そのものを失う。
extension HarnessSettingsPaletteCardTests {
  private static let opus = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
  private static let gpt = HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")

  private func noted(
    _ candidate: HarnessFallbackCandidate, _ note: String
  ) -> HarnessFallbackCandidate {
    HarnessFallbackCandidate(kind: candidate.kind, model: candidate.model, note: note)
  }

  private func openNoteEditor(
    _ candidate: HarnessFallbackCandidate, in fx: PaletteFixture
  ) throws -> MessageTextView {
    let render = fx.settings.render
    render.selected = try XCTUnwrap(
      render.rows.firstIndex { $0.label == "\(candidate.model) (\(candidate.kind.rawValue))" })
    flush(fx.window)
    send(Key.right, "\u{F703}", to: fx.window)
    pumpMain(until: { fx.window.firstResponder is MessageTextView }, "用途メモの入力欄がフォーカスを得る")
    return try XCTUnwrap(fx.window.firstResponder as? MessageTextView)
  }

  func testUsageNoteIsSavedByEnterClearedWhenEmptyAndKeptByEscape() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([Self.opus, Self.gpt])
    let fx = try makePalette(store: store, dir: makeDir("card-note", git: true))
    fx.settings.openSubpalette(.harnessFallback)
    flush(fx.window)
    let chain = { store.snapshot().globalFallbackPriority }

    _ = try openNoteEditor(Self.gpt, in: fx)
    send(0, "a", to: fx.window)
    send(11, "b", to: fx.window)
    send(Key.backspace, "\u{7F}", to: fx.window)
    send(Key.tab, "\t", to: fx.window)
    send(Key.enter, "\r", to: fx.window)
    XCTAssertEqual(chain(), [Self.opus, noted(Self.gpt, "a")], "⌫ は文字だけを消し、⇥ はタブ文字を入れない")
    let render = fx.settings.render
    XCTAssertEqual(
      render.rows.firstIndex { $0.label == "gpt-5.4 (codex)" }, render.selected, "編集した候補の行へ戻る")

    let reopened = try openNoteEditor(Self.gpt, in: fx)
    XCTAssertEqual(reopened.string, "a", "保存済みのメモから編集を始める")
    send(11, "b", to: fx.window)
    send(Key.escape, "\u{1B}", to: fx.window)
    XCTAssertEqual(chain(), [Self.opus, noted(Self.gpt, "a")], "⎋ は保存しない")

    try openNoteEditor(Self.gpt, in: fx).selectAll(nil)
    send(Key.backspace, "\u{7F}", to: fx.window)
    send(Key.enter, "\r", to: fx.window)
    XCTAssertEqual(chain(), [Self.opus, Self.gpt], "空で確定するとメモを消す")
  }

  func testUsageNoteEditingFollowsItsCandidateAcrossExternalChanges() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([Self.opus, Self.gpt])
    let fx = try makePalette(store: store, dir: makeDir("card-note-external", git: true))
    _ = store.addChangeObserver { [signals = fx.context.policySignals] _ in signals.bump() }
    fx.settings.openSubpalette(.harnessFallback)
    flush(fx.window)

    let field = try openNoteEditor(Self.gpt, in: fx)
    send(0, "a", to: fx.window)
    try store.setGlobalFallbackPriority([Self.gpt, Self.opus])
    nextTurn()
    flush(fx.window)
    XCTAssertTrue(fx.window.firstResponder === field, "並べ替えでは編集を続ける")
    send(Key.enter, "\r", to: fx.window)
    XCTAssertEqual(
      store.snapshot().globalFallbackPriority, [noted(Self.gpt, "a"), Self.opus],
      "編集を始めた候補へ保存する")

    _ = try openNoteEditor(Self.opus, in: fx)
    send(0, "a", to: fx.window)
    try store.setGlobalFallbackPriority([Self.gpt])
    pumpMain(
      until: { fx.settings.render.rows.contains { $0.label == "gpt-5.4 (codex)" } },
      "編集中の候補が無くなると一覧へ戻る")
    XCTAssertEqual(store.snapshot().globalFallbackPriority, [Self.gpt], "無くなった候補を書き戻さない")
  }
}
