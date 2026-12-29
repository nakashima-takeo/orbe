import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class PaletteCardCustomBodyTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123
  private let kDown: UInt16 = 125
  private let kUp: UInt16 = 126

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

  func testCustomBodyDelegatesFocusArrowsEnterTabBacktabAndEscapeCleanly() throws {
    let (settings, window) = makeSettingsPalette()
    var dismissed = false
    var applied: [SettingChange] = []
    settings.onDismiss = { dismissed = true }
    settings.onApply = { change, _ in applied.append(change) }

    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)
    XCTAssertEqual(textView.string, "claude")

    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(textView.selectedRange().location, 5, "← が入力欄のキャレット移動として届く")

    send(kTab, "\t", to: window)
    XCTAssertEqual(editor.activeAgent, "codex", "Tab 1 押しで 1 タブだけ進む")
    XCTAssertEqual(textView.string, "codex --no-daemon")
    XCTAssertEqual(textView.selectedRange().location, 17, "タブ切替後はキャレットが末尾に置かれる")

    send(kTab, "\u{19}", [.shift], to: window)
    XCTAssertEqual(editor.activeAgent, "claude", "Shift+Tab 1 押しで 1 タブだけ戻る")
    XCTAssertEqual(textView.selectedRange().location, 6, "戻ったタブでもキャレットが末尾に置かれる")

    send(49, " ", to: window)
    send(45, "n", to: window)
    send(kReturn, "\r", to: window)
    XCTAssertEqual(applied, [SettingChange(SettingKeys.agentCommandClaude, "claude n")])
    XCTAssertNotNil(settings.agentLaunchCommandEditor, "確定後も編集画面に留まる")

    send(kEsc, "\u{1B}", to: window)
    XCTAssertFalse(dismissed, "Esc 1 押しで二重発火してパレットごと閉じない")
    XCTAssertNil(settings.agentLaunchCommandEditor)
    send(0, "f", to: window)
    XCTAssertEqual(settings.render.query, "f", "root 復帰後に絞り込み欄へ打鍵が届く")
  }

  func testComposingKeysAreGuardedAndTabSwitchOrResetSyncsWithoutCorruption() throws {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "CUSTOM=1 claude"
    let (settings, window) = makeSettingsPalette(global: global)
    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)

    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(textView.hasMarkedText(), "前提: IME 変換中")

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

    textView.setMarkedText(
      "かん", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.selectTab("codex")
    flush(window)
    XCTAssertEqual(editor.drafts["codex"], "codex --no-daemon", "新タブの下書きが汚染されない")
    XCTAssertEqual(textView.string, "codex --no-daemon", "入力欄が新タブの文字列へ揃う")
    XCTAssertFalse(textView.hasMarkedText(), "切替時に変換状態が解除される")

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

  func testCustomBodyPassesUpAndDownArrowsToWrappedTextView() throws {
    let (settings, window) = makeSettingsPalette()
    var upCalls = 0
    var downCalls = 0
    let origUp = settings.render.onUp
    let origDown = settings.render.onDown
    settings.render.onUp = {
      upCalls += 1
      origUp()
    }
    settings.render.onDown = {
      downCalls += 1
      origDown()
    }

    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)
    editor.currentDraft = Array(repeating: "very-long-option", count: 14).joined(separator: " ")
    flush(window)

    let endLoc = textView.selectedRange().location
    XCTAssertGreaterThan(endLoc, 100, "前提: 折り返しが発生する長さで末尾にキャレットがある")

    send(kUp, "\u{F700}", to: window)
    let afterUp = textView.selectedRange().location
    XCTAssertLessThan(afterUp, endLoc, "↑ が入力欄へ素通しされ上の折り返し行へ移動する")
    XCTAssertEqual(upCalls, 0, "customBody 表示中はカード器の onUp を発火しない")

    send(kDown, "\u{F701}", to: window)
    let afterDown = textView.selectedRange().location
    XCTAssertGreaterThan(afterDown, afterUp, "↓ が入力欄へ素通しされ下の折り返し行へ戻る")
    XCTAssertEqual(downCalls, 0, "customBody 表示中はカード器の onDown を発火しない")
  }

  func testCommandTextFieldDisablesAutomaticTextInterventions() throws {
    let (settings, window) = makeSettingsPalette()
    let (_, textView) = try openAgentLaunchCommands(settings, in: window)

    XCTAssertFalse(textView.isAutomaticQuoteSubstitutionEnabled)
    XCTAssertFalse(textView.isAutomaticDashSubstitutionEnabled)
    XCTAssertFalse(textView.isAutomaticTextReplacementEnabled)
    XCTAssertFalse(textView.smartInsertDeleteEnabled)
    XCTAssertFalse(textView.isAutomaticSpellingCorrectionEnabled)
    XCTAssertFalse(textView.isGrammarCheckingEnabled)
    XCTAssertFalse(textView.isAutomaticTextCompletionEnabled)
    XCTAssertEqual(textView.inlinePredictionType, .no)
    XCTAssertEqual(textView.mathExpressionCompletionType, .no)
    XCTAssertEqual(textView.writingToolsBehavior, .none)
  }

  func testCommandTextFieldHeightCapsAtFourLines() throws {
    let (settings, window) = makeSettingsPalette()
    let (editor, textView) = try openAgentLaunchCommands(settings, in: window)
    let scroll = try XCTUnwrap(textView.enclosingScrollView)

    XCTAssertEqual(scroll.frame.height, 20, accuracy: 0.5, "1 行時は実レイアウト高 20pt")

    editor.currentDraft = Array(repeating: "very-long-option", count: 30).joined(separator: " ")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 80, accuracy: 0.5, "4 行（80pt）で上限に達する")

    editor.currentDraft = Array(repeating: "very-long-option", count: 80).joined(separator: " ")
    flush(window)
    XCTAssertEqual(scroll.frame.height, 80, accuracy: 0.5, "さらに長くしても 80pt を超えない")
  }
}
