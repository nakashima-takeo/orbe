import AppKit
import XCTest

@testable import Orbe

/// ヘルプのキーボード可視化のイベント解決（NSEvent → キー id / 修飾同期）を固定する。
/// 特に「修飾キーが変わったら非修飾キーを落とす」（残すと、打鍵が無くても別の行に一致する）が要。
final class HelpKeyMonitorTests: OrbeTestCase {
  private func key(
    _ chars: String, type: NSEvent.EventType = .keyDown,
    modifierFlags: NSEvent.ModifierFlags = [], isARepeat: Bool = false
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: modifierFlags, timestamp: 0, windowNumber: 0,
      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: isARepeat,
      keyCode: 0)!
  }

  private func flags(_ modifierFlags: NSEvent.ModifierFlags, raw: UInt = 0) -> NSEvent {
    NSEvent.keyEvent(
      with: .flagsChanged, location: .zero,
      modifierFlags: NSEvent.ModifierFlags(rawValue: modifierFlags.rawValue | raw),
      timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: 0)!
  }

  /// 本物の ↑ の打鍵。矢印キーには、fn を押していなくても `.function` と `.numericPad` が付く。
  private func upArrow(
    _ modifierFlags: NSEvent.ModifierFlags, isARepeat: Bool = false
  ) -> NSEvent {
    key(
      String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!),
      modifierFlags: modifierFlags.union([.function, .numericPad]), isARepeat: isARepeat)
  }

  /// ヘルプ表示中の ⌘ 併用 keyDown は消費して実動作（メニュー keyEquivalent 含む）を抑止し、
  /// 点灯にだけ使う。素通しは ⌘H（トグル閉じ）だけ。変換中も同じ。
  func testConsumesCommandKeyDownExceptHelpToggle() {
    for composing in [false, true] {
      func consumes(_ event: NSEvent) -> Bool {
        HelpKeyMonitor.consumesKeyDown(event, composing: composing)
      }
      XCTAssertTrue(consumes(key("q", modifierFlags: .command)), "⌘Q 終了")
      XCTAssertTrue(consumes(key("h", modifierFlags: [.command, .option])), "⌘⌥H ほかを隠す")
      XCTAssertTrue(consumes(upArrow([.command, .option])), "⌘⌥↑")
      // ⌘H だけは閉じ経路（performKeyEquivalent のトグル特例）へ素通し。
      XCTAssertFalse(consumes(key("h", modifierFlags: .command)))
    }
  }

  /// ⌘ の無い keyDown は、一覧にある修飾キーつきの組み合わせだけを消費する。検索欄への入力と、欄の編集のキーは奪わない。
  /// 変換中は、その組み合わせも入力メソッドへ渡す。
  func testConsumesListedCombosWithoutCommandUnlessComposing() {
    let listed = [
      ("⌥↑", upArrow(.option)), ("⌃O", key("o", modifierFlags: .control)),
      ("⌃⇧⇥", key("\u{19}", modifierFlags: [.control, .shift])),
    ]
    for (name, event) in listed {
      XCTAssertTrue(HelpKeyMonitor.consumesKeyDown(event, composing: false), name)
      XCTAssertFalse(HelpKeyMonitor.consumesKeyDown(event, composing: true), "変換中の \(name)")
    }
    let unlisted = [
      ("a", key("a")), ("↵", key("\r")), ("⌥O", key("o", modifierFlags: .option)),
      ("⌃A", key("a", modifierFlags: .control)), ("⌥⇧↑", upArrow([.option, .shift])),
    ]
    for (name, event) in unlisted {
      XCTAssertFalse(HelpKeyMonitor.consumesKeyDown(event, composing: false), name)
    }
  }

  func testKeyIDResolvesCharactersAndSpecialKeys() {
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("h")), "h")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("T")), "t")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("0")), "0")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("/")), "/")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key(" ")), "space")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("\u{1b}")), "esc")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("\t")), "tab")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("\r")), "return")
    // ↑↓ は ud に合流、←→ は独立。
    func arrow(_ k: NSEvent.SpecialKey) -> NSEvent { key(String(UnicodeScalar(k.rawValue)!)) }
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.upArrow)), "ud")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.downArrow)), "ud")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.leftArrow)), "left")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.rightArrow)), "right")
    // F キーは可視化対象外。
    XCTAssertNil(HelpKeyMonitor.keyID(for: arrow(.f1)))
  }

  /// ⇧ 併用の記号は shift 後の文字で届く（charactersIgnoringModifiers は Shift だけ反映）ため、
  /// base キーへ戻して解決する（⌘⇧] の点灯・行一致の前提）。
  func testKeyIDMapsShiftedSymbolsToBaseKeys() {
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("}")), "]")
  }

  func testSyncingModifiersDistinguishesLeftRight() {
    // 左 ⌘ 押下（device マスク 0x0008）。
    let leftCmd = flags(.command, raw: 0x0008)
    var pressed = HelpKeyMonitor.syncingModifiers([], with: leftCmd)
    XCTAssertEqual(pressed, ["cmd"])
    // 右 ⇧ 追加（device マスク 0x0004）。
    let addRShift = flags([.command, .shift], raw: 0x0008 | 0x0004)
    pressed = HelpKeyMonitor.syncingModifiers(pressed, with: addRShift)
    XCTAssertEqual(pressed, ["cmd", "rshift"])
  }

  func testCommandReleaseClearsResidualKeys() {
    // ⌘T 押下中（t の keyUp は ⌘ 押下中は配られない）→ ⌘ 解放で t の残留を全クリア。
    let pressed: Set<String> = ["cmd", "t"]
    let released = HelpKeyMonitor.syncingModifiers(pressed, with: flags([]))
    XCTAssertEqual(released, [])
  }

  func testCommandReleaseKeepsHeldModifiers() {
    // ⌘⇧ 押下から ⌘ だけ離す → ⇧ は flags に残っているので点灯を維持し、非修飾キーだけ落ちる。
    let pressed: Set<String> = ["cmd", "shift", "t"]
    let released = HelpKeyMonitor.syncingModifiers(pressed, with: flags(.shift, raw: 0x0002))
    XCTAssertEqual(released, ["shift"])
  }

  /// 修飾キーを押す・離すだけでは、押したままのキーと組み合わさらない。組み合わさると、打鍵が無くても ⌃O や ⌘↑ の行に
  /// 一致し、該当行を見せるために検索語と絞り込みが消える。
  func testModifierChangeDropsHeldKeys() {
    XCTAssertEqual(
      HelpKeyMonitor.syncingModifiers(["o"], with: flags(.control, raw: 0x0001)), ["ctrl"],
      "o を離す前に ⌃ を押す")
    XCTAssertEqual(
      HelpKeyMonitor.syncingModifiers(["cmd", "opt", "ud"], with: flags(.command, raw: 0x0008)),
      ["cmd"], "⌘⌥↑ の ⌥ を先に離す")
  }

  /// 押し続けたまま修飾キーを先に離しても、リピートは別の行の組み合わせにならない。そうなると、該当行を見せるために
  /// 検索語と絞り込みが消える。
  func testRepeatAfterModifierReleaseDoesNotLightAnotherCombo() {
    let model = HelpModel()
    XCTAssertNil(HelpKeyMonitor.handle(upArrow([.command, .option]), model: model))
    _ = HelpKeyMonitor.handle(flags(.command, raw: 0x0008), model: model)
    XCTAssertNil(HelpKeyMonitor.handle(upArrow(.command, isARepeat: true), model: model))
    XCTAssertEqual(model.pressed, ["cmd"])
  }

  /// 押し始めを消費したキーのリピートは、修飾キーを先に離した後も検索欄へ渡さない。次に押し直した打鍵は渡す。
  func testRepeatOfConsumedPressStaysConsumedAfterModifierRelease() {
    let model = HelpModel()
    XCTAssertNil(HelpKeyMonitor.handle(key("c", modifierFlags: .control), model: model))
    _ = HelpKeyMonitor.handle(flags([]), model: model)
    XCTAssertNil(HelpKeyMonitor.handle(key("c", isARepeat: true), model: model))
    XCTAssertEqual(model.pressed, [])
    XCTAssertNotNil(HelpKeyMonitor.handle(key("c"), model: model))
  }
}
