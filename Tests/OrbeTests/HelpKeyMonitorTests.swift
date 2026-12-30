import AppKit
import XCTest

@testable import Orbe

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

  private func upArrow(
    _ modifierFlags: NSEvent.ModifierFlags, isARepeat: Bool = false
  ) -> NSEvent {
    key(
      String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!),
      modifierFlags: modifierFlags.union([.function, .numericPad]), isARepeat: isARepeat)
  }

  func testConsumesCommandKeyDownExceptHelpToggle() {
    for composing in [false, true] {
      func consumes(_ event: NSEvent) -> Bool {
        HelpKeyMonitor.consumesKeyDown(event, composing: composing)
      }
      XCTAssertTrue(consumes(key("q", modifierFlags: .command)), "⌘Q 画面を閉じる")
      XCTAssertTrue(consumes(key("h", modifierFlags: [.command, .option])), "⌘⌥H ほかを隠す")
      XCTAssertTrue(consumes(upArrow([.command, .option])), "⌘⌥↑")
      XCTAssertFalse(consumes(key("h", modifierFlags: .command)))
    }
  }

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
    func arrow(_ k: NSEvent.SpecialKey) -> NSEvent { key(String(UnicodeScalar(k.rawValue)!)) }
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.upArrow)), "ud")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.downArrow)), "ud")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.leftArrow)), "left")
    XCTAssertEqual(HelpKeyMonitor.keyID(for: arrow(.rightArrow)), "right")
    XCTAssertNil(HelpKeyMonitor.keyID(for: arrow(.f1)))
  }

  func testKeyIDMapsShiftedSymbolsToBaseKeys() {
    XCTAssertEqual(HelpKeyMonitor.keyID(for: key("}")), "]")
  }

  func testSyncingModifiersDistinguishesLeftRight() {
    let leftCmd = flags(.command, raw: 0x0008)
    var pressed = HelpKeyMonitor.syncingModifiers([], with: leftCmd)
    XCTAssertEqual(pressed, ["cmd"])
    let addRShift = flags([.command, .shift], raw: 0x0008 | 0x0004)
    pressed = HelpKeyMonitor.syncingModifiers(pressed, with: addRShift)
    XCTAssertEqual(pressed, ["cmd", "rshift"])
  }

  func testCommandReleaseKeepsHeldModifiers() {
    let pressed: Set<String> = ["cmd", "shift", "t"]
    let released = HelpKeyMonitor.syncingModifiers(pressed, with: flags(.shift, raw: 0x0002))
    XCTAssertEqual(released, ["shift"])
  }

  func testModifierChangeDropsHeldKeys() {
    XCTAssertEqual(
      HelpKeyMonitor.syncingModifiers(["o"], with: flags(.control, raw: 0x0001)), ["ctrl"],
      "o を離す前に ⌃ を押す")
    XCTAssertEqual(
      HelpKeyMonitor.syncingModifiers(["cmd", "opt", "ud"], with: flags(.command, raw: 0x0008)),
      ["cmd"], "⌘⌥↑ の ⌥ を先に離す")
  }

  func testRepeatAfterModifierReleaseDoesNotLightAnotherCombo() {
    let model = HelpModel()
    XCTAssertNil(HelpKeyMonitor.handle(upArrow([.command, .option]), model: model))
    _ = HelpKeyMonitor.handle(flags(.command, raw: 0x0008), model: model)
    XCTAssertNil(HelpKeyMonitor.handle(upArrow(.command, isARepeat: true), model: model))
    XCTAssertEqual(model.pressed, ["cmd"])
  }

  func testRepeatOfConsumedPressStaysConsumedAfterModifierRelease() {
    let model = HelpModel()
    XCTAssertNil(HelpKeyMonitor.handle(key("c", modifierFlags: .control), model: model))
    _ = HelpKeyMonitor.handle(flags([]), model: model)
    XCTAssertNil(HelpKeyMonitor.handle(key("c", isARepeat: true), model: model))
    XCTAssertEqual(model.pressed, [])
    XCTAssertNotNil(HelpKeyMonitor.handle(key("c"), model: model))
  }
}
