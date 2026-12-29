import AppKit
import Observation
import XCTest

@testable import Orbe

extension HarnessStreamFocusTests {
  func testDelayedToolContentRemovingDiffRowsEvacuatesDirectBody() throws {
    let entries: [HarnessEntry] = [edit([diffA])]
    let stage = try makeStage(source(entries))
    let stream = stage.stream
    stream.toggleLogExpanded("wg-0")
    stage.settle()
    let diff = try textView(containing: "let value = 2", in: stage)
    XCTAssertEqual(
      diff.streamFocusScope,
      HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(0)))
    select(diff, in: stage)
    let unchanged = HarnessACPToolContent.diff(
      path: "a.swift", oldText: "let value = 1\n", newText: "let value = 1\n")
    stream.previewSource = source(
      entries + [.toolContent(id: "edit", title: "a.swift", content: [unchanged])])
    stream.rebuildCommittedForDisplayedSession()
    assertComposerFocus(in: stage)
    XCTAssertEqual(diff.selectedRange().length, 0)
  }

  func testNestedDiffSelectionFollowsStepGroupAndAllLogCollapses() throws {
    let stage = try makeStage(source([.thought(text: "確認事項"), edit([diffA])]))
    let stream = stage.stream
    stream.toggleExpandAllLogs()
    stage.settle()
    let stepId = "wg-0-tool-edit"
    let diff = try textView(containing: "let value = 2", in: stage)
    XCTAssertEqual(
      diff.streamFocusScope,
      HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0", stepId], logPart: .body(0)))
    select(diff, in: stage)
    stream.toggleLogExpanded("wg-0-thought-0")
    stage.settle()
    assertSelection(diff, in: stage)
    for id in [stepId, "wg-0"] {
      stream.toggleLogExpanded(id)
      assertComposerFocus(in: stage)
      stage.settle()
      stream.toggleLogExpanded(id)
      stage.settle()
      select(try textView(containing: "let value = 2", in: stage), in: stage)
    }
    deliverKeyDown(.key("o", .control), to: stage.window)
    XCTAssertFalse(stream.expandAllLogs)
    assertComposerFocus(in: stage)
  }

  func testDelayedToolContentKeepsSelectedFirstDiffWhenSecondDisappears() throws {
    let stage = try expandedEditStage()
    let first = try textView(containing: "let value = 2", in: stage)
    let second = try textView(containing: "let other = 4", in: stage)
    XCTAssertEqual(first.streamFocusScope, editScope(.body(0)))
    XCTAssertEqual(second.streamFocusScope, editScope(.body(1)))
    select(first, in: stage)

    updateEdit(in: stage, from: editEntries, to: [diffA])
    assertSelection(first, in: stage)
    stage.settle()
    XCTAssertTrue(try textView(containing: "let value = 2", in: stage) === first)
    XCTAssertFalse(stage.views(HarnessSelectableTextView.self).contains { $0 === second })
    assertSelection(first, in: stage)
  }

  func testDelayedToolContentEvacuatesSelectedSecondDiffBeforeUpdatingDisplayedItems() throws {
    let stage = try expandedEditStage()
    let second = try textView(containing: "let other = 4", in: stage)
    XCTAssertEqual(second.streamFocusScope, editScope(.body(1)))
    select(second, in: stage)

    try assertEvacuationBeforeUpdate(in: stage) {
      updateEdit(in: stage, from: editEntries, to: [diffA])
    }
    stage.settle()
    XCTAssertFalse(stage.views(HarnessSelectableTextView.self).contains { $0 === second })
    assertComposerFocus(in: stage)
  }

  private func assertEvacuationBeforeUpdate(in stage: HarnessSearchStage, update: () -> Void) throws
  {
    let stream = stage.stream
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    let selected = stage.window.firstResponder as? HarnessSelectableTextView
    let evacuatedBeforeUpdate = LockedBox(false)
    withObservationTracking {
      _ = stream.displayedItems
    } onChange: {
      MainActor.assumeIsolated {
        evacuatedBeforeUpdate.set(
          stage.window.firstResponder === composer && (selected?.selectedRange().length ?? 0) == 0)
      }
    }
    update()
    XCTAssertTrue(evacuatedBeforeUpdate.get())
    assertComposerFocus(in: stage)
  }

  func testDelayedToolContentKeepsSelectedDiffWhenItsPositionChanges() throws {
    let stage = try expandedEditStage()
    let second = try textView(containing: "let other = 4", in: stage)
    select(second, in: stage)

    updateEdit(in: stage, from: editEntries, to: [diffB()])
    stage.settle()
    XCTAssertTrue(try textView(containing: "let other = 4", in: stage) === second)
    XCTAssertEqual(second.streamFocusScope, editScope(.body(1)))
    assertSelection(second, in: stage)
  }

  func testSelectedPathSurvivesLossOfDiffRowsAndEvacuatesWhenLinked() throws {
    let preview = edit([diffA], status: .failed)
    let stage = try expandedToolStage(preview)
    let path = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .path(0))
    let (responder, range) = try selectWord(in: path, on: stage)

    let unchanged = HarnessACPToolContent.diff(path: "a.swift", oldText: "x", newText: "x")
    let update = HarnessEntry.toolContent(id: "edit", title: "a.swift", content: [unchanged])
    stage.show(source([preview, update]))
    XCTAssertTrue(stage.window.firstResponder === responder)
    XCTAssertEqual(selectedRange(of: responder), range)
    XCTAssertFalse(
      stage.views(HarnessSelectableTextView.self).contains { $0.string.contains("let value") })

    stage.stream.previewSource = source([edit([unchanged])])
    stage.stream.rebuildCommittedForDisplayedSession()
    assertComposerFocus(in: stage)
  }

  func testSelectedDiffSurvivesPathBecomingALink() throws {
    let stage = try makeStage(source([edit([diffA], status: .failed)]))
    stage.stream.toggleLogExpanded("wg-0")
    stage.settle()
    let diff = try textView(containing: "let value = 2", in: stage)
    select(diff, in: stage)

    stage.show(source([edit([diffA])]))
    assertSelection(diff, in: stage)
    XCTAssertFalse(
      stage.views(HarnessStreamFocusScopeAnchorView.self).contains {
        $0.scope.logPart == .path(0)
      })
  }

  func testSelectedOutputSurvivesRemovalOfPrecedingDiff() throws {
    let output = HarnessACPToolContent.text("Output")
    let entry = edit([diffA, output])
    let stage = try expandedToolStage(entry)
    let scope = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(1))
    let (responder, range) = try selectWord(in: scope, on: stage)

    stage.show(source([entry, .toolContent(id: "edit", title: "a.swift", content: [output])]))
    XCTAssertTrue(stage.window.firstResponder === responder)
    XCTAssertEqual(selectedRange(of: responder), range)
    XCTAssertEqual(
      stage.stream.focusCoordinator.streamFocusScope(of: responder, in: stage.host), scope)
  }

  func testIdenticalToolOutputKeepsSelectionWhenContentBecomesDiff() throws {
    try assertToolOutputSelectionSurvives(replacingContentWith: diffA)
  }

  func testIdenticalToolOutputKeepsSelectionWhenContentDisappears() throws {
    try assertToolOutputSelectionSurvives(replacingContentWith: .text(""))
  }

  func testIdenticalToolOutputEvacuatesSelectedContentBeforeDiffReplacement() throws {
    try assertToolContentEvacuates(before: diffA)
  }

  func testIdenticalToolOutputEvacuatesSelectedContentBeforeRemoval() throws {
    try assertToolContentEvacuates(before: .text(""))
  }

  private func assertToolOutputSelectionSurvives(
    replacingContentWith replacement: HarnessACPToolContent
  ) throws {
    let entry = edit([.text("OK")], output: "OK")
    let stage = try expandedToolStage(entry)
    let scope = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(1))
    let (responder, range) = try selectWord(in: scope, on: stage)

    updateEdit(in: stage, from: [entry], to: [replacement])
    XCTAssertTrue(stage.window.firstResponder === responder)
    stage.settle()
    XCTAssertTrue(stage.window.firstResponder === responder)
    XCTAssertEqual(selectedRange(of: responder), range)
    XCTAssertEqual(
      stage.stream.focusCoordinator.streamFocusScope(of: responder, in: stage.host), scope)
    XCTAssertTrue(stage.host.ownsKeyRouting)
  }

  private func assertToolContentEvacuates(before replacement: HarnessACPToolContent) throws {
    let entry = edit([.text("OK")], output: "OK")
    let stage = try expandedToolStage(entry)
    let scope = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(0))
    _ = try selectWord(in: scope, on: stage)

    try assertEvacuationBeforeUpdate(in: stage) {
      updateEdit(in: stage, from: [entry], to: [replacement])
    }
    stage.settle()
    assertComposerFocus(in: stage)
  }

  func testMovedDiffKeepsSelectionWhenNoteAndPathDisappear() throws {
    let entry = edit([.text("補足"), diffB()], status: .failed)
    let stage = try expandedToolStage(entry)
    let diff = try textView(containing: "let other = 4", in: stage)
    let scope = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(1))
    XCTAssertEqual(diff.streamFocusScope, scope)
    select(diff, in: stage)

    updateEdit(in: stage, from: [entry], to: [diffB(path: "")])
    assertSelection(diff, in: stage)
    stage.settle()
    XCTAssertTrue(try textView(containing: "let other = 4", in: stage) === diff)
    XCTAssertEqual(diff.streamFocusScope, scope)
    assertSelection(diff, in: stage)
  }

  func testMovedDiffEvacuatesSelectedPathBeforeNoteAndPathDisappear() throws {
    let entry = edit([.text("補足"), diffB()], status: .failed)
    let stage = try expandedToolStage(entry)
    let path = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .path(1))
    _ = try selectWord(in: path, on: stage)

    try assertEvacuationBeforeUpdate(in: stage) {
      updateEdit(in: stage, from: [entry], to: [diffB(path: "")])
    }
    stage.settle()
    XCTAssertFalse(
      stage.views(HarnessStreamFocusScopeAnchorView.self).contains { $0.scope == path })
    assertComposerFocus(in: stage)
  }

  private func expandedToolStage(_ entry: HarnessEntry) throws -> HarnessSearchStage {
    let stage = try makeStage(source([entry]))
    placeOffscreen(stage.window)
    stage.stream.toggleLogExpanded("wg-0")
    stage.settle()
    return stage
  }

  private var diffA: HarnessACPToolContent {
    .diff(path: "a.swift", oldText: "let value = 1\n", newText: "let value = 2\n")
  }

  private func diffB(path: String = "b.swift") -> HarnessACPToolContent {
    .diff(path: path, oldText: "let other = 3\n", newText: "let other = 4\n")
  }

  private func edit(
    _ content: [HarnessACPToolContent], status: HarnessToolEntryStatus = .completed,
    output: String = ""
  ) -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: "edit", title: "a.swift", kind: "edit", status: status,
        content: content, output: output))
  }

  private var editEntries: [HarnessEntry] {
    [.thought(text: "確認事項"), edit([diffA, diffB()])]
  }

  private func editScope(_ part: HarnessStreamFocusScope.LogPart) -> HarnessStreamFocusScope {
    .init(itemId: "wg-0", expandedIds: ["wg-0", "wg-0-tool-edit"], logPart: part)
  }

  private func expandedEditStage() throws -> HarnessSearchStage {
    let stage = try makeStage(source(editEntries))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    return stage
  }

  private func updateEdit(
    in stage: HarnessSearchStage, from entries: [HarnessEntry], to content: [HarnessACPToolContent]
  ) {
    let update = HarnessEntry.toolContent(id: "edit", title: "a.swift", content: content)
    stage.stream.previewSource = source(entries + [update])
    stage.stream.rebuildCommittedForDisplayedSession()
  }
}
