import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class TerminalScreenInputTests: OrbeTestCase {
  private struct Expected {
    let mode: Mode
    let key: TerminalKeyPress
    let bytes: String

    init(_ mode: Mode, _ key: TerminalKeyPress, _ bytes: String) {
      self.mode = mode
      self.key = key
      self.bytes = bytes
    }
  }

  private enum Mode: String {
    case initial = ""
    case applicationCursor = "\u{1b}[?1h"
    case bracketedPaste = "\u{1b}[?2004h"
    case kitty = "\u{1b}[>1u"
    case kittyWithReleases = "\u{1b}[>3u"
  }

  private func screen(_ mode: Mode) throws -> TerminalScreen {
    let screen = try TerminalScreen(
      size: HostedShell.size, launchSettings: TerminalLaunchSettings(Ghostty.shared.config),
      settings: HostedShell.settings(.dark), workingDirectory: nil)
    Array(mode.rawValue.utf8).withUnsafeBytes(screen.process)
    return screen
  }

  private func text(_ bytes: [UInt8]) -> String? { String(bytes: bytes, encoding: .utf8) }

  func testAKeyIsEncodedForTheModeOfTheProgramWithoutKeyBindings() throws {
    let expected: [Expected] = [
      .init(.initial, .init(.named(.enter)), "\r"),
      .init(.initial, .init(.named(.enter), modifiers: .alt), "\u{1b}\r"),
      .init(.initial, .init(.named(.escape)), "\u{1b}"),
      .init(.initial, .init(.named(.space)), " "),
      .init(.initial, .init(.named(.up)), "\u{1b}[A"),
      .init(.initial, .init(.named(.up), modifiers: .control), "\u{1b}[1;5A"),
      .init(.initial, .init(.named(.tab), modifiers: .shift), "\u{1b}[Z"),
      .init(.initial, .init(.named(.left), modifiers: .alt), "\u{1b}[1;3D"),
      .init(.initial, .init(.named(.left), modifiers: .command), "\u{1b}[1;9D"),
      .init(.initial, .init(.character("c"), modifiers: .control), "\u{03}"),
      .init(.initial, .init(.character("b"), modifiers: .alt), "\u{1b}b"),
      .init(.initial, .init(.character("é"), modifiers: .shift), "É"),
      .init(.applicationCursor, .init(.named(.up)), "\u{1b}OA"),
      .init(.kitty, .init(.named(.enter), modifiers: .control), "\u{1b}[13;5u"),
      .init(.kitty, .init(.character("c"), modifiers: .control), "\u{1b}[99;5u"),
      .init(.kitty, .init(.character("b"), modifiers: .alt), "\u{1b}[98;3u"),
      .init(.kitty, .init(.character("a"), modifiers: .shift), "A"),
      .init(.kitty, .init(.character("1"), modifiers: .shift), "\u{1b}[49;2u"),
      .init(.kittyWithReleases, .init(.named(.escape)), "\u{1b}[27u\u{1b}[27;1:3u"),
    ]
    for item in expected {
      XCTAssertEqual(
        text(try screen(item.mode).encoded(item.key)), item.bytes, "\(item.mode) \(item.key)")
    }
  }

  func testAPasteIsEncodedForTheModeOfTheProgram() throws {
    let pasted = Array("a\nb\u{1b}[201~\u{03}".utf8)
    XCTAssertEqual(text(try screen(.initial).encoded(pasting: pasted)), "a\rb [201~ ")
    XCTAssertEqual(
      text(try screen(.bracketedPaste).encoded(pasting: pasted)),
      "\u{1b}[200~a\nb [201~ \u{1b}[201~")
    XCTAssertEqual(try screen(.bracketedPaste).encoded(pasting: []), [], "空の貼り付け")
  }

  func testAPasteLongerThanAFrameIsWrappedOnce() throws {
    let host = try startTerminalHost()
    let peer = try host.peer()
    let text = [UInt8](repeating: UInt8(ascii: "a"), count: Frame.payloadLimit + 1)
    peer.send(
      .launch(
        .python(
          """
          import os, tty
          tty.setraw(0)
          print("\\033[?2004hready", flush=True)
          data = bytearray()
          while not data.endswith(b"\\033[201~"):
              data += os.read(0, 65536)
          print(len(data), data.count(b"\\033"), flush=True)
          os.read(0, 1)
          """), as: host.newID()))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    peer.waitForText("ready")

    peer.send(.paste(text))
    peer.send(.pasteEnd)

    peer.waitForText("\(text.count + 12) 2")
  }
}
