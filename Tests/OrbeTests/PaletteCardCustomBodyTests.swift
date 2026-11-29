import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `PaletteCard` の `customBody` 外部フォーカス委譲（キー素通し・焦点往復）と、`CommandTextField` の
/// IME 変換中タブ切替/リセット同期・ペースト改行エラー・最大 4 行伸長を実 `OrbeWindow` 上で固定する。
///
/// 壊れると何が起きるか: 設定パレットで「エージェントの起動コマンド」へ潜っても入力欄へ打てない、
/// 矢印や ↵ をカード器が奪う、⇥/⇧⇥ や Esc が二重発火して 2 タブ飛ぶ・パレットごと閉じる、
/// IME 変換中に別タブへ切り替えると新タブの下書きが旧タブの文字で汚染される、リセット後も変換中文字が画面に残る。
@MainActor
final class PaletteCardCustomBodyTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123

  private func makeSettingsPalette(
    global: SettingsLayer = SettingsLayer()
  ) -> (SettingsPaletteModel, NSWindow) {
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: global),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja))
    let window = mount(settings.render)
    settings.focus()
    flush(window)
    return (settings, window)
  }

  private func openAgentLaunchCommands(_ settings: SettingsPaletteModel, in window: NSWindow)
    throws -> (AgentLaunchCommandEditorModel, MessageTextView)
  {
    let cmdIdx = try XCTUnwrap(settings.rootRowIndex(for: .defaultAgent)) + 1
    settings.render.selected = cmdIdx
    settings.render.onActivate()
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "CommandTextField が焦点を得る")
    let editor = try XCTUnwrap(settings.agentLaunchCommandEditor)
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)
    return (editor, textView)
  }

  /// customBody への入場・左右矢印・打鍵・単発 Tab/Shift+Tab・Enter 確定留まり・単発 Esc 復帰で
  /// root 入力欄へ焦点が戻る 3 契約を、実 `OrbeWindow` ＋ 実 `NSEvent` で通して確かめる。
  func testCustomBodyDelegatesFocusArrowsEnterTabBacktabAndEscapeCleanly() throws {
    let (settings, window) = makeSettingsPalette()
    var dismissed = false
    var applied: [SettingChange] = []
    settings.onDismiss = { dismissed = true }
    settings.onApply = { change, _ in applied.append(change) }

    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)
    XCTAssertEqual(textView.string, "claude")

    // ← でキャレットが左へ 1 つ動き（カード器が奪わない）、文字を挿入できる。
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(textView.selectedRange().location, 5, "← が入力欄のキャレット移動として届く")

    // Tab / Shift+Tab は 1 押しでちょうど 1 タブだけ進退する（カード器との二重発火がない）。
    send(kTab, "\t", to: window)
    XCTAssertEqual(editor.activeAgent, "codex", "Tab 1 押しで 1 タブだけ進む")
    XCTAssertEqual(textView.string, "codex --no-daemon")
    XCTAssertEqual(textView.selectedRange().location, 17, "タブ切替後はキャレットが末尾に置かれる")

    send(kTab, "\u{19}", [.shift], to: window)
    XCTAssertEqual(editor.activeAgent, "claude", "Shift+Tab 1 押しで 1 タブだけ戻る")
    XCTAssertEqual(textView.selectedRange().location, 6, "戻ったタブでもキャレットが末尾に置かれる")

    // 打鍵 → ↵ で確定し画面に留まる。
    send(49, " ", to: window)
    send(45, "n", to: window)
    send(kReturn, "\r", to: window)
    XCTAssertEqual(applied, [SettingChange(SettingKeys.agentCommandClaude, "claude n")])
    XCTAssertNotNil(settings.agentLaunchCommandEditor, "確定後も編集画面に留まる")

    // Esc 1 押しで編集画面だけ閉じ、パレット自体は閉じず root 入力欄へ焦点が戻る。
    send(kEsc, "\u{1B}", to: window)
    XCTAssertFalse(dismissed, "Esc 1 押しで二重発火してパレットごと閉じない")
    XCTAssertNil(settings.agentLaunchCommandEditor)
    send(0, "f", to: window)
    XCTAssertEqual(settings.render.query, "f", "root 復帰後に絞り込み欄へ打鍵が届く")
  }

  /// IME 変換中の Tab/Shift+Tab/Esc は誤発火せず、変換中に別タブへ切り替えても新タブの下書きが
  /// 旧タブの文字で汚染されず、変換中にリセットしても変換中文字を破棄して入力欄がモデルへ揃う。
  func testComposingKeysAreGuardedAndTabSwitchOrResetSyncsWithoutCorruption() throws {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "CUSTOM=1 claude"
    let (settings, window) = makeSettingsPalette(global: global)
    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)

    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(textView.hasMarkedText(), "前提: IME 変換中")

    // 変換中の Tab / Shift+Tab / Esc はタブ切替や画面閉じを誤爆しない（各キー前に変換中を張り直す）。
    send(kTab, "\t", to: window)
    XCTAssertEqual(editor.activeAgent, "claude", "変換中の Tab はタブを切り替えない")
    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    send(kTab, "\u{19}", [.shift], to: window)
    XCTAssertEqual(editor.activeAgent, "claude", "変換中の Shift+Tab はタブを切り替えない")
    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    send(kEsc, "\u{1B}", to: window)
    XCTAssertNotNil(settings.agentLaunchCommandEditor, "変換中は Esc で閉じない")

    // 変換中のまま別タブへ切り替えても、新タブ（codex）の下書きを旧タブ文字で汚染しない。
    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.selectTab("codex")
    flush(window)
    XCTAssertEqual(editor.drafts["codex"], "codex --no-daemon", "新タブの下書きが汚染されない")
    XCTAssertEqual(textView.string, "codex --no-daemon", "入力欄が新タブの文字列へ揃う")
    XCTAssertFalse(textView.hasMarkedText(), "切替時に変換状態が解除される")

    // 変換中にリセットしても変換中文字が画面へ残らず基準値へ揃う。
    editor.selectTab("claude")
    flush(window)
    textView.setMarkedText(
      "あいう", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.reset()
    flush(window)
    XCTAssertEqual(editor.currentDraft, "claude")
    XCTAssertEqual(textView.string, "claude", "変換中リセットでも画面の入力欄が基準値へ揃う")
    XCTAssertFalse(textView.hasMarkedText())
  }

  /// 改行を含む文字列をテスト専用の名前付きペーストボードから貼り付けると `.controlCharacter` エラーになり確定を拒否する。
  func testPastingNewlineTriggersControlCharacterErrorAndBlocksConfirm() throws {
    let (settings, window) = makeSettingsPalette()
    var applied: [SettingChange] = []
    settings.onApply = { change, _ in applied.append(change) }
    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)

    let pasteboard = NSPasteboard(name: .init("orbe.test.command-field.\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("claude\n--model opus", forType: .string)

    textView.setSelectedRange(NSRange(location: 0, length: (textView.string as NSString).length))
    XCTAssertTrue(textView.readSelection(from: pasteboard, type: .string))
    flush(window)

    XCTAssertEqual(editor.displayedError, .controlCharacter, "貼り付けた改行を制御文字エラーとして検知する")
    send(kReturn, "\r", to: window)
    XCTAssertTrue(applied.isEmpty, "改行を含む貼り付け後は確定を拒否する")
  }

  /// `CommandTextField` は長いコマンドで最大 4 行まで伸長し、4 行を超えてもそれ以上伸びない。
  func testCommandTextFieldHeightCapsAtFourLines() throws {
    let (settings, window) = makeSettingsPalette()
    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)

    let oneLine = textView.fittingHeight(width: 200, maxLines: CommandTextField.maxLines)
    editor.currentDraft = Array(repeating: "very-long-option", count: 20).joined(separator: " ")
    flush(window)
    let capped = textView.fittingHeight(width: 200, maxLines: CommandTextField.maxLines)

    XCTAssertEqual(oneLine, 20, accuracy: 0.5, "1 行時は 20pt")
    XCTAssertEqual(capped, 80, accuracy: 0.5, "4 行（80pt）で上限に達する")
  }
}
