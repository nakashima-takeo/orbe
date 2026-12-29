import AppKit
import XCTest

@testable import Orbe

extension SurfaceKeyInputTests {
  private final class FakeInputContext: NSTextInputContext {
    var onEvent: ((NSTextInputClient) -> Void)?
    override func handleEvent(_ event: NSEvent) -> Bool {
      onEvent?(client)
      return true
    }
  }

  @MainActor
  func testCommitsOutsideKeyDownArriveAsTypedText() throws {
    for mode in [TtyDumpTab.Mode.paste, .kitty] {
      let dump = try dump(mode)
      dump.tab.surface!.insertText("漢字", replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertEqual(dump.next(), TtyDumpTab.hex("漢字"), "\(mode)")
    }
  }

  @MainActor
  func testACommitWhileOfferingACommandKeyArrivesAsTypedText() throws {
    let dump = try dump(.paste)
    let surface = dump.tab.surface!
    let context = FakeInputContext(client: surface)
    surface.textInputContext = context
    surface.markedText = NSMutableAttributedString(string: "かん")
    context.onEvent = {
      $0.insertText("感", replacementRange: NSRange(location: NSNotFound, length: 0))
      $0.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }
    XCTAssertFalse(surface.offerKeyEquivalentToInputMethod(.key("v")), "コマンドが届いた＝使わなかった")
    XCTAssertFalse(surface.hasMarkedText())
    XCTAssertEqual(dump.next(), TtyDumpTab.hex("感"))
  }
}
