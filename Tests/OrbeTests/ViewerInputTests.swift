import Foundation
import OrbeTerminalCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class ViewerInputTests: OrbeTestCase {
  private final class Receiver: TerminalReceiver {
    func receive(_ update: HostedTerminal.Update) {}
  }

  private static let owner = "持ち主"
  private static let pasteStart = "\u{1b}[200~"
  private static let pasteEnd = "\u{1b}[201~"
  private static let text = String(repeating: "あいう\n", count: 2_000)

  // isReading ができるまで入力を読まず、その後に「end」まで読んだ列を書き出す。
  private static let reader = """
    import os, signal, sys, time, tty
    started, reading, received = sys.argv[1:]
    signal.alarm(120)
    tty.setraw(0)
    os.write(1, started.encode() + b"ready")
    while not os.path.exists(reading):
        time.sleep(0.01)
    data = b""
    while not data.endswith(b"end"):
        data += os.read(0, 65536)
    with open(received + ".writing", "wb") as file:
        file.write(data)
    os.rename(received + ".writing", received)
    """

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testAKeyIsWrittenToItsEndAndAStartedPasteIsClosed() {
    let end = Self.pasteEnd
    for (written, unwritten, ending) in [
      ("", "ab", ""), ("a", "b\r", ""), ("\u{1b}[1;5", "Ab", "A"), ("\u{1b}", "[Ab", "[A"),
      ("\u{1b}", "\rb", "\r"), ("\u{1b}O", "Pb", "P"), ("\u{1b}[M", " !!b", " !!"),
      ("\u{1b}]5522;a", "b\u{1b}\\c", "b\u{1b}\\"), ("\u{1b}]5522;a", "b\u{7}c", "b\u{7}"),
      ("\u{1b}]a", "b\rc", "b"), ("\u{1b}[1", "\rb", ""),
      ("\u{1b}", "[200~ab" + end, "[200~" + end), (Self.pasteStart + "a", "b\r" + end, end),
      (Self.pasteStart + "a\u{1b}[2", "01~b", "01~"), (Self.pasteStart + end + "a", "b", ""),
    ] {
      let input = ViewerInput(owner: Self.owner)
      input.wrote(written.utf8, upToEnd: false)
      XCTAssertEqual(input.discard(unwritten.utf8), Array(ending.utf8), "\(written) \(unwritten)")
    }
    let (two, four) = (Array("é".utf8), Array("😀".utf8))
    for character in [two, Array("あ".utf8), four] {
      let input = ViewerInput(owner: Self.owner)
      input.wrote(character.prefix(1), upToEnd: false)
      XCTAssertEqual(input.discard(character.dropFirst() + two), Array(character.dropFirst()))
    }
  }

  func testTheNextKeyIsNotTheRestOfTheKeyWrittenBefore() {
    let input = ViewerInput(owner: Self.owner)
    input.wrote("\u{1b}".utf8, upToEnd: true)
    XCTAssertEqual(input.discard("\rls".utf8), [])

    let paste = ViewerInput(owner: Self.owner)
    paste.wrote(Self.pasteStart.utf8, upToEnd: true)
    XCTAssertEqual(paste.discard("ls\r".utf8), Array(Self.pasteEnd.utf8), "印と中身が別の入力")
  }

  func testAPasteIsCutBetweenCharactersAndClosedOnlyWhenItWasOpened() throws {
    for isBracketed in [true, false] {
      let received = try received(isBracketed ? "\u{1b}[?2004h" : "") { terminal, viewer in
        terminal.paste(Array(Self.text.utf8), from: viewer)
        terminal.discardInput(of: Self.owner, in: DispatchGroup())
        terminal.paste(Array("late".utf8), from: viewer)
        terminal.write(Array("late".utf8), from: viewer)
      }

      let (start, end) = isBracketed ? (Self.pasteStart, Self.pasteEnd) : ("", "")
      XCTAssertTrue(received.hasPrefix(start) && received.hasSuffix(end + "end"), received)
      let pasted = received.dropFirst(start.count).dropLast((end + "end").count)
      let text = isBracketed ? Self.text : Self.text.replacingOccurrences(of: "\n", with: "\r")
      XCTAssertTrue(!pasted.isEmpty && text.hasPrefix(pasted), String(pasted))
      XCTAssertLessThan(pasted.count, text.count)
    }
  }

  func testAPasteThatWasNotStartedLeavesNothingAndTheOtherInputRemains() throws {
    let before = String(repeating: "m", count: 5_000)
    let received = try received("\u{1b}[?2004h") { terminal, viewer in
      terminal.write(Array(before.utf8))
      terminal.paste(Array(Self.text.utf8), from: viewer)
      terminal.discardInput(of: Self.owner, in: DispatchGroup())
    }
    XCTAssertEqual(received, before + "end")
  }

  func testTheInputOfEveryScreenOfTheOwnerIsDiscarded() throws {
    let before = String(repeating: "m", count: 5_000)
    let received = try received("") { terminal, left in
      func type(_ text: String, from viewer: Receiver) {
        terminal.takeControl(for: viewer)
        terminal.write(Array(text.utf8), from: viewer)
      }
      let (attached, other, unmarked, later) = (Receiver(), Receiver(), Receiver(), Receiver())
      terminal.attach(attached, as: .additional(name: "別の画面", owner: Self.owner))
      terminal.attach(other, as: .additional(name: "別の画面", owner: "ほかの持ち主"))
      terminal.attach(unmarked, as: .additional(name: "別の画面"))
      terminal.write(Array(before.utf8))
      type("left", from: left)
      terminal.detach(left)
      type("other", from: other)
      type("unmarked", from: unmarked)
      type("attached", from: attached)

      terminal.discardInput(of: Self.owner, in: DispatchGroup())

      type("attached", from: attached)
      terminal.detach(attached)
      terminal.attach(later, as: .additional(name: "別の画面", owner: Self.owner))
      type("later", from: later)
    }
    XCTAssertEqual(received, before + "other" + "unmarked" + "later" + "end")
  }

  func testAPasteLeftOpenByAScreenThatLeftIsClosed() throws {
    let (paste, unread) = (Self.pasteStart + "abc", String(repeating: "m", count: 5_000))
    for (before, isDiscarded, expected) in [
      ("", false, paste + Self.pasteEnd), ("", true, paste + Self.pasteEnd),
      (unread, false, unread + paste + Self.pasteEnd), (unread, true, unread),
    ] {
      let received = try received("\u{1b}[?2004h") { terminal, viewer in
        terminal.write(Array(before.utf8))
        for part in [Self.pasteStart, "abc"] { terminal.write(Array(part.utf8), from: viewer) }
        terminal.detach(viewer)
        if isDiscarded { terminal.discardInput(of: Self.owner, in: DispatchGroup()) }
      }
      XCTAssertEqual(received, expected + "end", "\(before.count) \(isDiscarded)")
    }
  }

  func testTheInputOfAScreenThatLeftIsWrittenToTheEnd() throws {
    let received = try received("\u{1b}[?2004h") { terminal, viewer in
      terminal.paste(Array(Self.text.utf8), from: viewer)
      terminal.detach(viewer)
    }
    XCTAssertEqual(received, Self.pasteStart + Self.text + Self.pasteEnd + "end")
  }

  private func received(
    _ modes: String, _ operate: (HostedTerminal, Receiver) -> Void
  ) throws -> String {
    let folder = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let (reading, received) = (
      folder.appendingPathComponent("reading"), folder.appendingPathComponent("received")
    )
    let shell = try host(.python(Self.reader, modes, reading.path, received.path))
    shell.waitForText("ready")
    let viewer = Receiver()
    shell.terminal.attach(viewer, as: .additional(name: "別の画面", owner: Self.owner))
    shell.terminal.takeControl(for: viewer)

    operate(shell.terminal, viewer)
    shell.type("end")
    XCTAssertTrue(FileManager.default.createFile(atPath: reading.path, contents: nil))

    pumpMain(
      until: { FileManager.default.fileExists(atPath: received.path) },
      timeout: ControlProcess.tabSettleTimeout, "シェルが「end」まで読む")
    return try XCTUnwrap(String(bytes: Data(contentsOf: received), encoding: .utf8))
  }
}
