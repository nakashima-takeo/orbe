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

    updateEdit(in: stage, to: [diffA])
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

    let stream = stage.stream
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    let evacuatedBeforeUpdate = LockedBox(false)
    withObservationTracking {
      _ = stream.displayedItems
    } onChange: {
      MainActor.assumeIsolated {
        evacuatedBeforeUpdate.set(
          stage.window.firstResponder === composer && second.selectedRange().length == 0)
      }
    }
    updateEdit(in: stage, to: [diffA])
    XCTAssertTrue(evacuatedBeforeUpdate.get())
    assertComposerFocus(in: stage)
    stage.settle()
    XCTAssertFalse(stage.views(HarnessSelectableTextView.self).contains { $0 === second })
    assertComposerFocus(in: stage)
  }

  func testDelayedToolContentKeepsSelectedDiffWhenItsPositionChanges() throws {
    let stage = try expandedEditStage()
    let second = try textView(containing: "let other = 4", in: stage)
    select(second, in: stage)

    updateEdit(in: stage, to: [diffB])
    stage.settle()
    XCTAssertTrue(try textView(containing: "let other = 4", in: stage) === second)
    XCTAssertEqual(second.streamFocusScope, editScope(.body(1)))
    assertSelection(second, in: stage)
  }

  func testSelectedPathSurvivesLossOfDiffRowsAndEvacuatesWhenLinked() throws {
    let preview = edit([diffA], status: .failed)
    let stage = try makeStage(source([preview]))
    placeOffscreen(stage.window)
    stage.stream.toggleLogExpanded("wg-0")
    stage.settle()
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
    let stage = try makeStage(source([entry]))
    placeOffscreen(stage.window)
    stage.stream.toggleLogExpanded("wg-0")
    stage.settle()
    let scope = HarnessStreamFocusScope(itemId: "wg-0", expandedIds: ["wg-0"], logPart: .body(1))
    let (responder, range) = try selectWord(in: scope, on: stage)

    stage.show(source([entry, .toolContent(id: "edit", title: "a.swift", content: [output])]))
    XCTAssertTrue(stage.window.firstResponder === responder)
    XCTAssertEqual(selectedRange(of: responder), range)
    XCTAssertEqual(
      stage.stream.focusCoordinator.streamFocusScope(of: responder, in: stage.host), scope)
  }

  private var diffA: HarnessACPToolContent {
    .diff(path: "a.swift", oldText: "let value = 1\n", newText: "let value = 2\n")
  }

  private var diffB: HarnessACPToolContent {
    .diff(path: "b.swift", oldText: "let other = 3\n", newText: "let other = 4\n")
  }

  private func edit(
    _ content: [HarnessACPToolContent], status: HarnessToolEntryStatus = .completed
  ) -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: "edit", title: "a.swift", kind: "edit", status: status,
        content: content, output: ""))
  }

  private var editEntries: [HarnessEntry] {
    [.thought(text: "確認事項"), edit([diffA, diffB])]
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

  private func updateEdit(in stage: HarnessSearchStage, to content: [HarnessACPToolContent]) {
    let update = HarnessEntry.toolContent(id: "edit", title: "a.swift", content: content)
    stage.stream.previewSource = source(editEntries + [update])
    stage.stream.rebuildCommittedForDisplayedSession()
  }
}
