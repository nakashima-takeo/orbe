import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerPaletteKeyTests: OrbeTestCase {
  private enum Key {
    static let backspace: UInt16 = 51
    static let escape: UInt16 = 53
    static let down: UInt16 = 125
  }

  private func openSettings() throws -> (WindowController, SettingsPaletteModel) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let wc = WindowController()
    XCTAssertTrue(wc.handleWindowKeyCommand(.showSettings))
    pumpMain(until: { wc.window.firstResponder is NSTextView }, "前提: 焦点は絞り込みの入力欄")
    return (wc, try XCTUnwrap(wc.model.settingsPalette))
  }

  private func press(
    _ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
    to wc: WindowController
  ) {
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wc.window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode)
    else { return XCTFail("キーイベントを作れない") }
    deliverKeyDown(event, to: wc.window)
    flush(wc.window)
  }

  private func down(_ wc: WindowController) {
    press(Key.down, "\u{F701}", [.numericPad, .function], to: wc)
  }

  private func backspace(_ wc: WindowController) {
    press(Key.backspace, "\u{7F}", to: wc)
  }

  private func compose(in field: NSTextView) {
    field.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(field.hasMarkedText(), "前提: 変換中")
  }

  private func overrideFontSize(_ palette: SettingsPaletteModel) -> Int {
    let fontIdx = palette.rootRowIndex(for: .fontSize)!
    palette.render.selected = 0
    palette.render.onActivate()
    palette.render.selected = fontIdx
    _ = palette.render.onRight()
    XCTAssertFalse(palette.render.rows[fontIdx].inherited, "前提: 上書きしている")
    return fontIdx
  }

  func testKeysWhileComposingGoToTheInputMethodInsteadOfThePalette() throws {
    let (wc, palette) = try openSettings()
    let fontIdx = overrideFontSize(palette)
    down(wc)
    XCTAssertEqual(palette.render.selected, fontIdx + 1, "前提: 変換していなければ ↓ で行が動く")
    palette.render.selected = fontIdx
    let field = try XCTUnwrap(wc.window.firstResponder as? NSTextView)

    compose(in: field)
    backspace(wc)
    XCTAssertFalse(palette.render.rows[fontIdx].inherited, "変換中の ⌫ で上書きは外れない")

    compose(in: field)
    down(wc)
    XCTAssertEqual(palette.render.selected, fontIdx, "変換中の ↓ で行は動かない")

    compose(in: field)
    press(Key.escape, "\u{1B}", to: wc)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "変換中の esc でパレットは閉じない")

    field.unmarkText()
    press(Key.escape, "\u{1B}", to: wc)
    XCTAssertEqual(wc.presentedOverlay, .none, "変換していない esc はパレットを閉じる")
  }

  func testBackspaceDeletesTheFilterTextFirstAndRevertsTheOverrideOfTheRowChosenFromTheEmptyFilter()
    throws
  {
    let (wc, palette) = try openSettings()
    let fontIdx = overrideFontSize(palette)
    press(0, "フ", to: wc)
    XCTAssertEqual(palette.render.query, "フ", "前提: 絞り込みの文字を打った")
    XCTAssertTrue(
      palette.render.rows[palette.render.selected].label.contains("フォントサイズ"),
      "前提: 上書きした行を選んでいる")

    backspace(wc)
    XCTAssertEqual(palette.render.query, "", "まず文字を消す")
    XCTAssertFalse(palette.render.rows[fontIdx].inherited, "文字を消した ⌫ では外さない")

    backspace(wc)
    XCTAssertEqual(palette.render.selected, 0, "消し切ると選択はスコープ行へ戻る")
    XCTAssertFalse(palette.render.rows[fontIdx].inherited, "消し切った直後の ⌫ は何も外さない")

    down(wc)
    backspace(wc)
    XCTAssertTrue(
      palette.render.rows[fontIdx].inherited,
      "選び直した行の上書きを外し、グローバルを継承する。testKeysWhileComposingGoToTheInputMethodInsteadOfThePalette の"
        + "「変換中の ⌫ で上書きは外れない」の対で、これが待たずに成り立たなくなったら、そのテストが確かめる時点も成り立たない")
  }
}
