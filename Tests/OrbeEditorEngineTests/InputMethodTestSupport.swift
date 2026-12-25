import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

final class FakeInputContext: NSTextInputContext {
  var onEvent: ((NSTextInputClient) -> Void)?
  var onDiscard: ((NSTextInputClient) -> Void)?
  var consumes = false
  private(set) var events = 0
  private(set) var discards = 0
  private(set) var invalidations = 0

  override func handleEvent(_ event: NSEvent) -> Bool {
    events += 1
    onEvent?(client)
    return consumes
  }

  override func discardMarkedText() {
    discards += 1
    onDiscard?(client)
  }

  override func invalidateCharacterCoordinates() { invalidations += 1 }
}

enum IMECall {
  case mark(String, selected: NSRange? = nil, replacement: NSRange = notFound)
  case markAttributed(NSAttributedString, selected: NSRange)
  case insert(String, replacement: NSRange = notFound)
  case unmark

  static let notFound = NSRange(location: NSNotFound, length: 0)

  @MainActor
  func send(to client: NSTextInputClient) {
    switch self {
    case .mark(let string, let selected, let replacement):
      client.setMarkedText(
        string, selectedRange: selected ?? NSRange(location: string.utf16.count, length: 0),
        replacementRange: replacement)
    case .markAttributed(let string, let selected):
      client.setMarkedText(string, selectedRange: selected, replacementRange: IMECall.notFound)
    case .insert(let string, let replacement):
      client.insertText(string, replacementRange: replacement)
    case .unmark:
      client.unmarkText()
    }
  }
}

@MainActor
extension EngineTestCase {
  @discardableResult
  func fakeInputMethod(_ opened: Opened) -> FakeInputContext {
    let context = FakeInputContext(client: opened.surface.placed.view)
    opened.surface.placed.view.textInputContext = context
    return context
  }

  func replay(
    _ calls: [IMECall], on opened: Opened, file: StaticString = #filePath, line: UInt = #line
  ) {
    let client = opened.surface.placed.view
    for (index, call) in calls.enumerated() {
      call.send(to: client)
      assertConsistent(opened, "呼び出し \(index)（\(call)）の後", file: file, line: line)
    }
  }

  func assertConsistent(
    _ opened: Opened, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let client = opened.surface.placed.view
    let text = opened.document.text
    let selected = client.selectedRange()
    XCTAssertLessThanOrEqual(NSMaxRange(selected), text.length, message, file: file, line: line)
    guard client.hasMarkedText() else {
      XCTAssertEqual(client.markedRange().location, NSNotFound, message, file: file, line: line)
      XCTAssertEqual(selected, opened.surface.selectedRange, message, file: file, line: line)
      return
    }
    let marked = client.markedRange()
    XCTAssertLessThanOrEqual(NSMaxRange(marked), text.length, message, file: file, line: line)
    XCTAssertTrue(
      selected.location >= marked.location && NSMaxRange(selected) <= NSMaxRange(marked),
      "\(message): 選択は未確定の中", file: file, line: line)
    if marked.length > 0 {
      XCTAssertEqual(
        client.attributedSubstring(forProposedRange: marked, actualRange: nil)?.string,
        text.substring(marked), message, file: file, line: line)
    }
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: NSMaxRange(marked), length: 0),
      "\(message): 契約の選択は未確定の末尾のキャレット", file: file, line: line)
  }

  func assertUndoRoundTrip(
    _ opened: Opened, first: String, last: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard let undo = opened.surface.placed.view.undoManager else { return XCTFail("undo が無い") }
    while undo.canUndo { undo.undo() }
    XCTAssertEqual(text(opened.document), first, "undo を尽くすと元の本文", file: file, line: line)
    while undo.canRedo { undo.redo() }
    XCTAssertEqual(text(opened.document), last, "redo を尽くすと最後の本文", file: file, line: line)
  }

  func privatePasteboard(_ opened: Opened) -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    opened.surface.placed.view.pasteboard = board
    addTeardownBlock { board.releaseGlobally() }
    return board
  }
}
