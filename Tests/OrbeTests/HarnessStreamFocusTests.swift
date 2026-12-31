import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStreamFocusTests: OrbeTestCase {
  private let selection = NSRange(location: 1, length: 2)

  func testRemovalDistinguishesAnItemFromItsExpandedContents() {
    let item = HarnessStreamFocusScope(itemId: "group")
    let group = item.enteringExpansion("group")
    let step = group.enteringExpansion("step")
    let removal = HarnessStreamFocusRemoval.targets(itemIds: ["answer"], expandedIds: ["step"])
    XCTAssertTrue(HarnessStreamFocusRemoval.none.isEmpty)
    XCTAssertFalse(HarnessStreamFocusRemoval.none.removes(step))
    XCTAssertFalse(removal.isEmpty)
    XCTAssertTrue(removal.removes(.init(itemId: "answer")))
    XCTAssertTrue(removal.removes(step))
    XCTAssertFalse(removal.removes(group))
    XCTAssertFalse(removal.removes(.init(itemId: "step")))
    XCTAssertFalse(HarnessStreamFocusRemoval.expanded("group").removes(item))
    XCTAssertTrue(HarnessStreamFocusRemoval.expanded("group").removes(step))
    XCTAssertFalse(HarnessStreamFocusRemoval.allExpanded.removes(item))
    XCTAssertTrue(HarnessStreamFocusRemoval.allExpanded.removes(group))
    XCTAssertTrue(HarnessStreamFocusRemoval.entireStream.removes(item))
  }

  func testPastAnswerKeepsSelectionAcrossOtherCollapsesAndMessageCommit() throws {
    let markdown = """
      # 見出し

      過去の回答

      ```
      let value = 1
      ```

      | 項目 | 値 |
      | --- | --- |
      | 表セル | 1 |
      """
    let entries: [HarnessEntry] = [
      .message(text: markdown), .toolRejected(tool: "Skill", error: "詳細", reason: nil),
    ]
    let stage = try makeStage(source(entries, pending: [.message(text: "生成中の回答")]))
    let stream = stage.stream
    for token in ["見出し", "過去の回答", "let value", "表セル"] {
      let view = try textView(containing: token, in: stage)
      XCTAssertEqual(view.streamFocusScope, HarnessStreamFocusScope(itemId: "c-0"))
    }
    let answer = try textView(containing: "過去の回答", in: stage)
    select(answer, in: stage)
    stream.toggleLogExpanded("c-1")
    stage.settle()
    stream.toggleLogExpanded("c-1")
    assertSelection(answer, in: stage)
    stream.toggleExpandAllLogs()
    stage.settle()
    deliverKeyDown(.key("o", .control), to: stage.window)
    XCTAssertFalse(stream.expandAllLogs)
    assertSelection(answer, in: stage)

    XCTAssertEqual(stream.streamingMessageItemId, "p-message-0")
    stage.show(source(entries + [.message(text: "確定した回答")]))
    XCTAssertNil(stream.streamingMessageItemId)
    XCTAssertEqual(stream.displayedItems.last?.id, "c-2")
    assertSelection(answer, in: stage)
    XCTAssertEqual(answer.selectedPlainText(), "去の")
  }

  func testSelectedStreamingMessageEvacuatesSynchronouslyOnCommit() throws {
    let stage = try makeStage(source([], pending: [.message(text: "生成中の回答")]))
    let answer = try textView(containing: "生成中の回答", in: stage)
    XCTAssertEqual(answer.streamFocusScope, HarnessStreamFocusScope(itemId: "p-message-0"))
    select(answer, in: stage)
    stage.stream.previewSource = source([.message(text: "生成中の回答")])
    stage.stream.reloadAll()
    assertComposerFocus(in: stage)
    XCTAssertEqual(answer.selectedRange().length, 0)
  }

  func testUserTurnKeepsDoubleClickedWordAcrossMessageCommitAndEvacuatesOnRemoval() throws {
    let turn = HarnessEntry.delivered(
      items: [.init(kind: .human, summary: "TextKit Swift", shown: "TextKit Swift")])
    let stage = try makeStage(source([turn], pending: [.message(text: "生成中の回答")]))
    placeOffscreen(stage.window)
    stage.settle()
    let view = try XCTUnwrap(stage.views(HarnessUserTurnTextView.self).first)
    let range = (view.string as NSString).range(of: "Swift")
    let rect = try XCTUnwrap(view.searchMatchRect(for: range))
    let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    deliverClick(at: point, in: stage.window, clickCount: 2)
    XCTAssertEqual(view.selectedPlainText(), "Swift")
    XCTAssertEqual(stage.stream.streamingMessageItemId, "p-message-0")

    let answer = HarnessEntry.message(text: "確定した回答")
    stage.show(source([turn, answer]))
    XCTAssertNil(stage.stream.streamingMessageItemId)
    XCTAssertEqual(stage.stream.displayedItems.last?.id, "c-1")
    XCTAssertTrue(stage.window.firstResponder === view)
    XCTAssertEqual(view.selectedRange(), range)
    XCTAssertEqual(view.streamFocusScope, .init(itemId: "c-0-0"))
    XCTAssertTrue(stage.host.ownsKeyRouting)

    stage.stream.previewSource = source([answer])
    stage.stream.rebuildCommittedForDisplayedSession()
    assertComposerFocus(in: stage)
    XCTAssertEqual(view.selectedRange().length, 0)
  }

  func selectWord(in scope: HarnessStreamFocusScope, on stage: HarnessSearchStage) throws
    -> (NSView, NSRange)
  {
    placeOffscreen(stage.window)
    stage.settle()
    let anchor = try XCTUnwrap(
      stage.views(HarnessStreamFocusScopeAnchorView.self).first { $0.scope == scope })
    let point = NSPoint(x: anchor.bounds.minX + 12, y: anchor.bounds.midY)
    deliverClick(at: anchor.convert(point, to: nil), in: stage.window, clickCount: 2)

    let responder = try XCTUnwrap(stage.window.firstResponder as? NSView)
    let range = selectedRange(of: responder)
    XCTAssertGreaterThan(range.length, 0)
    XCTAssertEqual(
      stage.stream.focusCoordinator.streamFocusScope(of: responder, in: stage.host), scope)
    return (responder, range)
  }

  func selectedRange(of view: NSView) -> NSRange {
    if let text = view as? NSTextView { return text.selectedRange() }
    return view.accessibilitySelectedTextRanges()?.first?.rangeValue
      ?? view.accessibilitySelectedTextRange()
  }

  func testSessionSwitchEvacuatesSelectionEvenWithMatchingItemIds() throws {
    let stage = try makeStage(DesignSceneFixtures.harnessSearchTwoSessionsSource())
    let answer = try textView(containing: "対象 A", in: stage)
    select(answer, in: stage)
    stage.stream.inspectSession("s2")
    XCTAssertEqual(stage.stream.displayedItems.last?.id, answer.streamFocusScope?.itemId)
    assertComposerFocus(in: stage)
  }

  func source(
    _ entries: [HarnessEntry], pending: [HarnessPendingEntry] = [], inquiries: [HarnessInquiry] = []
  ) -> HarnessStreamModel.PreviewSource {
    .init(
      screenMode: .stream(banner: nil), cwd: TestScratch.caseDir.path,
      sessions: [
        DesignSceneFixtures.harnessLiveSession(
          "s1", seq: 1, state: pending.isEmpty ? .idle : .working)
      ],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending],
      activeGroupsByParent: [:], inquiries: inquiries, waitsBySession: [:],
      hasRunningTurn: !pending.isEmpty)
  }

  func makeStage(_ source: HarnessStreamModel.PreviewSource) throws -> HarnessSearchStage {
    let stage = try HarnessSearchStage(source: source, size: NSSize(width: 920, height: 900))
    addTeardownBlock { @MainActor in stage.tearDown() }
    return stage
  }

  func textView(containing text: String, in stage: HarnessSearchStage) throws
    -> HarnessSelectableTextView
  {
    try XCTUnwrap(stage.views(HarnessSelectableTextView.self).first { $0.string.contains(text) })
  }

  func select(_ view: NSTextView, in stage: HarnessSearchStage) {
    XCTAssertTrue(stage.window.makeFirstResponder(view))
    view.setSelectedRange(selection)
    assertSelection(view, in: stage)
  }

  func assertSelection(
    _ view: NSTextView, in stage: HarnessSearchStage,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(stage.window.firstResponder === view, file: file, line: line)
    XCTAssertEqual(view.selectedRange(), selection, file: file, line: line)
    XCTAssertTrue(stage.host.ownsKeyRouting, file: file, line: line)
  }

  func assertComposerFocus(
    in stage: HarnessSearchStage, file: StaticString = #filePath, line: UInt = #line
  ) {
    let composer = stage.stream.focusCoordinator.composerTextView
    XCTAssertNotNil(composer, file: file, line: line)
    XCTAssertTrue(stage.window.firstResponder === composer, file: file, line: line)
    XCTAssertTrue(stage.host.ownsKeyRouting, file: file, line: line)
  }
}

extension HarnessStreamFocusTests {
  func testSwiftUISelectionsUseFullWidthAnchorsInsideEachExpansion() throws {
    let meta = HarnessTurnMeta(kind: .claude, model: nil, durationMs: 100)
    let stage = try makeStage(
      source([
        .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: meta)),
        .toolRejected(tool: "Skill", error: "詳細", reason: nil),
        .parentHandoff(
          .init(
            fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 1,
            changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
            totalResumableChildCount: 0)),
        .thought(text: "確認事項"), .thought(text: "確認結果"),
      ]))
    let stream = stage.stream
    stream.toggleExpandAllLogs()
    stage.settle()
    let scopes: [HarnessStreamFocusScope] = [
      .init(itemId: "c-0"),
      .init(itemId: "c-1", expandedIds: ["c-1"], logPart: .body(0)),
      .init(itemId: "c-2", expandedIds: ["c-2"]),
      .init(itemId: "wg-3", expandedIds: ["wg-3", "wg-3-thought-0"], logPart: .body(0)),
    ]
    for scope in scopes {
      let anchor = try XCTUnwrap(
        stage.views(HarnessStreamFocusScopeAnchorView.self).first { $0.scope == scope })
      XCTAssertGreaterThan(anchor.bounds.width, 200, "短い本文でも表示幅を確保する")
      let document = try XCTUnwrap(anchor.enclosingScrollView?.documentView)
      let text = NSTextView(frame: anchor.convert(anchor.bounds, to: document))
      text.isEditable = false
      text.isVerticallyResizable = false
      text.string = "選択範囲"
      document.addSubview(text)
      defer { text.removeFromSuperview() }
      XCTAssertEqual(stream.focusCoordinator.streamFocusScope(of: text, in: stage.host), scope)
      select(text, in: stage)
      stream.evacuateOtherInStream(removing: .targets(itemIds: ["p-message-0"], expandedIds: []))
      assertSelection(text, in: stage)
      if let id = scope.expandedIds.last {
        stream.toggleLogExpanded(id)
      } else {
        stream.evacuateOtherInStream(removing: .allExpanded)
        assertSelection(text, in: stage)
        stream.evacuateOtherInStream(removing: .targets(itemIds: [scope.itemId], expandedIds: []))
      }
      assertComposerFocus(in: stage)
      stage.settle()
    }
  }

  func testFieldEditorUsesHostInOutermostScrollDocumentAndRequiresMajorityOverlap() throws {
    let stage = try makeStage(source([]))
    let coordinator = stage.stream.focusCoordinator
    let document = scrollDocument(in: stage.host)
    let scope = HarnessStreamFocusScope(itemId: "meta")
    let anchor = HarnessStreamFocusScopeAnchorView(scope: scope)
    anchor.frame = NSRect(x: 0, y: 20, width: 200, height: 20)
    document.addSubview(anchor)
    let inner = NSScrollView(frame: anchor.frame)
    document.addSubview(inner)
    let field = StreamSelectionField(frame: inner.bounds)
    inner.documentView = field
    let editor = NSTextView(frame: NSRect(x: 0, y: 20, width: 600, height: 20))
    editor.isFieldEditor = true
    editor.delegate = field
    document.addSubview(editor)
    XCTAssertEqual(coordinator.streamFocusScope(of: editor, in: stage.host), scope)
    editor.isFieldEditor = false
    XCTAssertNil(coordinator.streamFocusScope(of: editor, in: stage.host))

    let view = NSView(frame: NSRect(x: 0, y: 20, width: 400, height: 20))
    document.addSubview(view)
    XCTAssertNil(coordinator.streamFocusScope(of: view, in: stage.host))
    view.frame.size.width = 399
    XCTAssertEqual(coordinator.streamFocusScope(of: view, in: stage.host), scope)
    anchor.isHidden = true
    XCTAssertNil(coordinator.streamFocusScope(of: view, in: stage.host))
  }

  func testOffscreenStreamSelectionTakesPrecedenceOverOverlappingRegions() throws {
    let stage = try makeStage(source([]))
    let coordinator = HarnessFocusCoordinator()
    let host = stage.host
    let document = scrollDocument(in: host)
    let scroll = try XCTUnwrap(document.enclosingScrollView)
    let scope = HarnessStreamFocusScope(itemId: "turn")
    let anchor = HarnessStreamFocusScopeAnchorView(scope: scope)
    anchor.frame = NSRect(x: 0, y: 20, width: 200, height: 24)
    document.addSubview(anchor)
    let text = NSTextView(frame: anchor.frame)
    text.string = "発話の本文"
    document.addSubview(text)
    select(text, in: stage)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
    scroll.reflectScrolledClipView(scroll.contentView)
    XCTAssertFalse(scroll.documentVisibleRect.intersects(text.frame))
    let overlap = NSView(frame: text.convert(text.bounds, to: host))
    host.addSubview(overlap)
    for region in [HarnessFocusCoordinator.ContentRegion.banner, .dock] {
      coordinator.registerRegionAnchor(overlap, for: region)
      XCTAssertEqual(coordinator.otherResponderRegion(overlap, in: host), region)
      XCTAssertEqual(coordinator.otherResponderRegion(text, in: host), .stream)
      coordinator.evacuateOtherInBanner(
        in: host, canCompose: false, hasDockPrompt: false, showsComposerInput: false)
      coordinator.evacuateOtherInDock(in: host)
      assertSelection(text, in: stage)
      coordinator.unregisterRegionAnchor(overlap, for: region)
    }
    coordinator.evacuateOtherInStream(
      removing: .targets(itemIds: ["turn"], expandedIds: []),
      in: host, canCompose: false, hasDockPrompt: false, showsComposerInput: false)
    XCTAssertTrue(stage.window.firstResponder === host)
    XCTAssertTrue(host.ownsKeyRouting)
  }

  func testOffscreenPermissionDiffSurvivesPartialStreamRemovalAndEvacuatesOnCardChange() throws {
    let inquiry = HarnessInquiry(
      id: "first", sessionId: "s1",
      kind: .permission(
        .init(
          toolCallId: "edit", title: "Edit", kind: "edit", options: [],
          materials: HarnessPermissionMaterials(
            content: [
              .diff(path: "a.swift", oldText: nil, newText: "let first = 1\n"),
              .diff(path: "b.swift", oldText: nil, newText: String(repeating: "next\n", count: 64)),
            ]))))
    let entry = HarnessEntry.tool(
      .init(
        id: "read", title: "Read", kind: "read", status: .completed,
        content: [.text("A"), .text("B")], output: ""))
    let stage = try makeStage(source([entry], inquiries: [inquiry]))
    let stream = stage.stream
    let coordinator = stream.focusCoordinator
    stream.toggleLogExpanded("wg-0")
    stage.settle()
    XCTAssertTrue(stream.isLogExpanded("wg-0"))
    XCTAssertEqual(stream.displayedItems.flattenedLogs.first?.bodyBlocks, [.code("A"), .code("B")])
    let diff = try textView(containing: "let first", in: stage)
    XCTAssertNil(diff.streamFocusScope)
    let dock = try XCTUnwrap(coordinator.dockFocusView)
    let dockAnchor = try XCTUnwrap(coordinator.anchorView(for: .dock))
    let streamAnchor = try XCTUnwrap(coordinator.anchorView(for: .stream))
    let inner = try XCTUnwrap(diff.enclosingScrollView)
    let scroll = try XCTUnwrap(inner.superview?.enclosingScrollView)
    let document = try XCTUnwrap(scroll.documentView)
    select(diff, in: stage)
    let body = diff.convert(diff.bounds, to: document)
    XCTAssertTrue(scroll.documentVisibleRect.intersects(body))
    let target = streamAnchor.convert(streamAnchor.bounds, to: document)
    let offset = scroll.documentVisibleRect.minY + body.midY - target.midY
    scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scroll.reflectScrolledClipView(scroll.contentView)
    stage.settle()
    XCTAssertFalse(scroll.documentVisibleRect.intersects(body))
    let rect = diff.convert(diff.bounds, to: stage.host)
    XCTAssertTrue(streamAnchor.convert(streamAnchor.bounds, to: stage.host).contains(rect))
    XCTAssertFalse(dockAnchor.convert(dockAnchor.bounds, to: stage.host).intersects(rect))
    XCTAssertEqual(coordinator.otherResponderRegion(diff, in: stage.host), .dock)
    assertSelection(diff, in: stage)

    let update = HarnessEntry.toolContent(id: "read", title: "Read", content: [.text("A")])
    stream.previewSource = source([entry, update], inquiries: [inquiry])
    stream.rebuildCommittedForDisplayedSession()
    XCTAssertEqual(stream.displayedItems.flattenedLogs.first?.bodyBlocks, [.code("A")])
    assertSelection(diff, in: stage)
    stage.settle()
    assertSelection(diff, in: stage)

    let next = HarnessInquiry(
      id: "second", sessionId: "s1",
      kind: .permission(.init(toolCallId: "run", title: "Run", options: [])))
    stream.inquiries = [next]
    stream.syncRuntimeSnapshot()
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, next.id)
    XCTAssertTrue(stage.window.firstResponder === dock)
    XCTAssertEqual(diff.selectedRange().length, 0)
    XCTAssertTrue(stage.host.ownsKeyRouting)
  }

  func testSelectableTextNeverInheritsScopeFromOverlappingAnchors() throws {
    let stage = try makeStage(source([]))
    let document = scrollDocument(in: stage.host)
    let anchor = HarnessStreamFocusScopeAnchorView(scope: .init(itemId: "turn"))
    anchor.frame = NSRect(x: 0, y: 20, width: 200, height: 24)
    document.addSubview(anchor)
    let text = HarnessSelectableTextView()
    text.frame = anchor.frame
    document.addSubview(text)
    let coordinator = stage.stream.focusCoordinator
    XCTAssertNil(coordinator.streamFocusScope(of: text, in: stage.host))
    text.streamFocusScope = HarnessStreamFocusScope(itemId: "answer")
    XCTAssertEqual(coordinator.streamFocusScope(of: text, in: stage.host), text.streamFocusScope)
  }

  private func scrollDocument(in host: HarnessTabHostView) -> NSView {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 150, width: 400, height: 100))
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    scroll.documentView = document
    host.addSubview(scroll)
    return document
  }
}

private final class StreamSelectionField: NSView, NSTextViewDelegate {}
