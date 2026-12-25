import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorMultiCursor() throws {
    let (scene, document) = try longScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    pane.occurrences.wordDelay.schedule = { _, fire in fire() }
    let surface = try engine(document)
    let view = surface.placed.view
    let word = (bodyText(document) as NSString).range(of: "offset")
    func run(_ selector: String) { view.perform(NSSelectorFromString(selector), with: nil) }
    let steps: [(label: String, action: () -> Void)] = [
      (
        "caret_on_word",
        {
          surface.updateFocus(true)
          pane.occurrences.focusDidChange(surfaceFocused: true, insideFace: true)
          document.surface.selectedRange = NSRange(location: word.location + 2, length: 0)
        }
      ),
      ("cmd_d_word", { run("addSelectionToNextFindMatch:") }),
      ("cmd_d_next", { run("addSelectionToNextFindMatch:") }),
      ("cmd_d_third", { run("addSelectionToNextFindMatch:") }),
      ("cmd_shift_l", { run("selectHighlights:") }),
      (
        "typed",
        { view.insertText("value", replacementRange: NSRange(location: NSNotFound, length: 0)) }
      ),
      (
        "insert_below",
        {
          run("cancelOperation:")
          run("insertCursorBelow:")
          run("insertCursorBelow:")
        }
      ),
      (
        "composing",
        {
          view.setMarkedText(
            "かな", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        }
      ),
      (
        "committed",
        { view.insertText("仮名", replacementRange: NSRange(location: NSNotFound, length: 0)) }
      ),
      ("escape", { run("cancelOperation:") }),
    ]
    try hostedFlow("editor_multi_cursor", scene.pane, steps: settled(pane, steps))
  }
}
