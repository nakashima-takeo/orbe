import AppKit
import Carbon.HIToolbox
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SurfaceClipboardTests: OrbeTestCase {
  private static let secret = "clipboard-secret"

  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
  }

  private var clipboard: String? { Ghostty.pasteboard.string(forType: .string) }

  private func setClipboard(_ text: String?) {
    Ghostty.pasteboard.clearContents()
    if let text { Ghostty.pasteboard.setString(text, forType: .string) }
  }

  private static let commandA = PhysicalKey(
    keyCode: kVK_ANSI_A, characters: "a", unmodified: "a", modifiers: .command)
  private static let commandC = PhysicalKey(
    keyCode: kVK_ANSI_C, characters: "c", unmodified: "c", modifiers: .command)
  private static let commandV = PhysicalKey(
    keyCode: kVK_ANSI_V, characters: "v", unmodified: "v", modifiers: .command)
  private static let commandShiftV = PhysicalKey(
    keyCode: kVK_ANSI_V, characters: "V", unmodified: "V", modifiers: [.command, .shift])

  private static func middleClick(into surface: SurfaceView) throws {
    let center = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
    for type in [CGEventType.otherMouseDown, .otherMouseUp] {
      let cgEvent = try XCTUnwrap(
        CGEvent(
          mouseEventSource: SyntheticInput.source, mouseType: type, mouseCursorPosition: center,
          mouseButton: .center))
      let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
      if type == .otherMouseDown {
        surface.otherMouseDown(with: event)
      } else {
        surface.otherMouseUp(with: event)
      }
    }
  }

  func testCommandVPastesClipboardTextInBracketedPaste() throws {
    let dump = try dump(.paste)
    let surface = dump.stream.surface
    setClipboard("日本語\nsecond line")

    Self.commandV.type(into: surface)

    let expected = TtyDumpTab.hex("\u{1b}[200~日本語\nsecond line\u{1b}[201~")
    XCTAssertEqual(dump.next(bytes: expected.count / 2), expected)
    PhysicalKey.a.type(into: surface)
    XCTAssertEqual(dump.next(bytes: 1), TtyDumpTab.hex("a"))
  }

  func testCommandVPastesMultiLineTextWithoutBracketedPaste() throws {
    let dump = try dump(.legacy)
    let surface = dump.stream.surface
    setClipboard("日本語\nsecond line")

    Self.commandV.type(into: surface)

    let expected = TtyDumpTab.hex("日本語\rsecond line")
    XCTAssertEqual(dump.next(bytes: expected.count / 2), expected)
    PhysicalKey.a.type(into: surface)
    XCTAssertEqual(dump.next(bytes: 1), TtyDumpTab.hex("a"))
  }

  func testCommandCCopiesSelectionToClipboard() throws {
    let dump = try dump(.legacy)
    Self.commandA.type(into: dump.tab.surface!)
    setClipboard("after select")

    Self.commandC.type(into: dump.tab.surface!)

    XCTAssertEqual(clipboard, "READY")
  }

  func testSelectingAloneCopiesSelectionToClipboard() throws {
    let dump = try dump(.legacy)
    setClipboard("before select")

    Self.commandA.type(into: dump.tab.surface!)

    XCTAssertEqual(clipboard, "READY")
  }

  func testMiddleClickPastesClipboardText() throws {
    let dump = try dump(.legacy)
    setClipboard("middle-click paste")

    try Self.middleClick(into: dump.tab.surface!)

    XCTAssertEqual(dump.next(), TtyDumpTab.hex("middle-click paste"))
  }

  func testMiddleClickPastesNothingUntilTheScreenIsRestored() throws {
    let dump = try dump(.paste)
    setClipboard("first\nsecond")
    let view = try XCTUnwrap(dump.tab.surface)

    view.surface?.inputHandling = .hold
    try Self.middleClick(into: view)
    view.surface?.inputHandling = .pass
    PhysicalKey.a.type(into: view)

    XCTAssertEqual(dump.next(), TtyDumpTab.hex("a"))
  }

  func testCommandShiftVPastesClipboardText() throws {
    let dump = try dump(.legacy)
    setClipboard("selection paste")

    Self.commandShiftV.type(into: dump.tab.surface!)

    XCTAssertEqual(dump.next(), TtyDumpTab.hex("selection paste"))
  }

  func testOSC52ReadGetsNoResponseRegardlessOfClipboard() throws {
    for contents in [Self.secret, nil] {
      setClipboard(contents)
      let dump = try dump(.osc52Read)

      let first = dump.next() ?? ""

      XCTAssertTrue(
        first.hasPrefix(TtyDumpTab.hex("\u{1b}]5522;")),
        "クリップボード \(contents ?? "空") で OSC 52 に応答が返った: \(first)")
    }
  }

  func testKittyClipboardReadIsDeniedRegardlessOfClipboard() throws {
    for contents in [Self.secret, nil] {
      setClipboard(contents)
      let dump = try dump(.kittyRead)

      XCTAssertEqual(
        dump.next(), Self.kittyReadDenied, "クリップボード \(contents ?? "空") で拒否以外が返った")
    }
  }

  func testKittyPrimaryReadIsUnsupportedEvenWhenReadsAllowed() throws {
    try useUserConfig("clipboard-read = allow\n")
    setClipboard(Self.secret)

    let dump = try dump(.kittyReadPrimary)

    XCTAssertEqual(dump.next(), TtyDumpTab.hex("\u{1b}]5522;type=read:status=ENOSYS\u{1b}\\"))
  }

  func testReadsRequiringConfirmationAreDenied() throws {
    try useUserConfig("clipboard-read = ask\n")
    setClipboard(Self.secret)
    let dump = try dump(.osc52Read)

    var received = ""
    while !received.contains(Self.kittyReadDenied), let chunk = dump.next() {
      received += chunk
    }

    XCTAssertTrue(received.contains(Self.kittyReadDenied), received)
    let leaked = TtyDumpTab.hex(Data(Self.secret.utf8).base64EncodedString())
    XCTAssertFalse(received.contains(leaked), "OSC 52 の応答に中身が渡った: \(received)")
  }

  func testOSC52WriteRequiringConfirmationLeavesClipboardUnchanged() throws {
    for (setting, expected) in [
      ("allow", TtyDumpTab.osc52WrittenText), ("ask", "before write"),
    ] {
      try useUserConfig("clipboard-write = \(setting)\n")
      setClipboard("before write")
      let dump = try dump(.osc52Write)

      XCTAssertEqual(dump.next(), Self.kittyReadDenied, setting)
      XCTAssertEqual(clipboard, expected, setting)
    }
  }

  func testKittyWriteWithCharsetMimeSetsClipboardText() throws {
    setClipboard("before write")
    let dump = try dump(.kittyWriteCharset)

    XCTAssertEqual(dump.next(), Self.kittyWriteDone)
    XCTAssertEqual(clipboard, TtyDumpTab.kittyWrittenText)
  }

  func testKittyWriteWithMimeMacOSDoesNotResolveAsTextLeavesClipboardUnchanged() throws {
    setClipboard("before write")
    let dump = try dump(.kittyWriteSpacedCharset)

    XCTAssertEqual(dump.next(), Self.kittyWriteDone)
    XCTAssertEqual(clipboard, "before write")
  }

  func testKittyWriteWithUTF16MimeLeavesClipboardUnchanged() throws {
    setClipboard("before write")
    let dump = try dump(.kittyWriteUTF16)

    XCTAssertEqual(dump.next(), Self.kittyWriteDone)
    XCTAssertEqual(clipboard, "before write")
  }

  private static let kittyReadDenied = TtyDumpTab.hex(
    "\u{1b}]5522;type=read:status=EPERM\u{1b}\\")
  private static let kittyWriteDone = TtyDumpTab.hex("\u{1b}]5522;type=write:status=DONE\u{1b}\\")
}
