import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class MultiCursorCommandsTests: XCTestCase {

  func testAddNextOccurrenceFindsJapaneseWordsInsideARun() {
    let d = EditCommand.addNextOccurrence
    XCTAssertEqual(Editing.runAll([d], on: "東京|都に行く。東京タワー").0, "[東京]都に行く。東京タワー")
    XCTAssertEqual(Editing.runAll([d, d], on: "東京|都に行く。東京タワー").0, "[東京]都に行く。[東京]タワー")
  }

  func testAddNextOccurrenceFindsLatinWordsInsideJapaneseText() {
    let d = EditCommand.addNextOccurrence
    let (text, state) = Editing.runAll([d, d], on: "iPh|one15を買った。iPhone15")
    XCTAssertEqual(state.cursors.count, 2, text)
    XCTAssertEqual(
      Editing.runAll([d, d], on: "言語は「Sw|ift」です。Swift").1.cursors.count, 2)
  }

  func testContinuationEndsWithAnyOtherCommand() {
    let d = EditCommand.addNextOccurrence
    XCTAssertNotNil(Editing.runAll([d, .selectAllOccurrences], on: "a|b ab").1.continuation)
    XCTAssertNil(Editing.runAll([d, .move(.right, extending: true)], on: "a|b ab").1.continuation)
    XCTAssertNil(Editing.runAll([d, .insert("x")], on: "a|b ab").1.continuation)
  }

  func testTextCommandsReachEveryCursor() {
    XCTAssertEqual(Editing.runAll([.changeCase(.upper)], on: "a|b c|d").0, "[AB] [CD]")
    XCTAssertEqual(Editing.runAll([.transpose], on: "ab|\ncd|").0, "ba|\ndc|")
    XCTAssertEqual(Editing.runAll([.deleteToLineStart], on: "ab|\ncd|").0, "|\n|")
    let (text, state) = Editing.parseAll("a|b\nc|d")
    let kill = EditCommands.run(.kill(forward: true), state, Editing.environment(text))
    XCTAssertEqual(Editing.renderAll(kill.edits.applied(to: text), kill.state.cursors), "a|\nc|")
    XCTAssertNotNil(kill.kill)
    let yank = EditCommands.run(.yank, state, Editing.environment(text, killBuffer: "Z"))
    XCTAssertEqual(
      Editing.renderAll(yank.edits.applied(to: text), yank.state.cursors), "aZ|b\ncZ|d")
  }
}
