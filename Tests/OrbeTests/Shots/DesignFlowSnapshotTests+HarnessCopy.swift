import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessCopyFlow() throws {
    enableSwiftUIAccessibility()
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessCopyFlowStage(size: NSSize(width: 920, height: 940), dark: dark)
      defer { stage.tearDown() }
      placeOffscreen(stage.window)

      try stage.showExpandedLog()
      try stage.selectAcrossSeparator()
      try stage.capture(index: 0, label: "log_diff_selected", dir: dir)
      try stage.scrollDiffToTrailingEdge()
      try stage.capture(index: 1, label: "log_diff_scrolled", dir: dir)

      stage.showPermissionCard()
      try stage.selectAcrossSeparator()
      try stage.capture(index: 2, label: "card_diff_selected", dir: dir)

      stage.showResponses()
      stage.movePointer(to: stage.pointOutsideResponses)
      try stage.capture(index: 3, label: "response_idle", dir: dir)
      let buttonBottoms = try responseCopyButtonBottoms(in: stage.window)
      XCTAssertEqual(buttonBottoms.count, HarnessCopyFlowStage.responses.count)
      for (offset, (response, buttonBottom)) in zip(
        HarnessCopyFlowStage.responses, buttonBottoms
      ).enumerated() {
        stage.movePointer(to: try stage.pointInside(response))
        try stage.capture(index: 4 + offset * 2, label: "\(response.ending)_hover", dir: dir)
        stage.movePointer(to: buttonBottom)
        deliverClick(at: buttonBottom, in: stage.window)
        flush(stage.window)
        XCTAssertEqual(
          AppPasteboard.current.string(forType: .string), response.markdown, response.ending)
        try stage.capture(index: 5 + offset * 2, label: "\(response.ending)_copied", dir: dir)
      }
    }
  }

  private func responseCopyButtonBottoms(in window: NSWindow) throws -> [NSPoint] {
    let title = L10n.string(.harnessCopyResponse, .ja)
    return try accessibilityNodes(in: window)
      .filter { $0.role == .button && $0.label == title }.map(\.frame)
      .sorted { $0.midY > $1.midY }
      .map { window.convertPoint(fromScreen: NSPoint(x: $0.midX, y: $0.minY + 2)) }
  }
}

@MainActor
private final class HarnessCopyFlowStage: HarnessWindowShotStage {
  struct Response {
    let ending: String
    let lastText: String
    let markdown: String
  }

  static let responses = [
    Response(ending: "sentence", lastText: "最終行が右端まで", markdown: sentenceEnding),
    Response(ending: "code", lastText: "swift build", markdown: codeEnding),
    Response(ending: "table", lastText: "128.4 秒", markdown: tableEnding),
  ]

  private static let sentenceEnding = """
    回答のコピーは、画面上の 1 つの回答を単位にします。

    ```
    swift test --filter HarnessSelectionAndCopyTests
    ```

    最終行が右端まで届く回答では、ポインタを載せている間だけボタンが末尾の数文字に重なります。普段は何も重ならず、行間も変わりません。コピー直後の印もボタンと同じ位置に出て、回答の文章そのものは少しも動きません。
    """

  private static let codeEnding = """
    1 行のコードで終わる回答でも、回答のボタンはコード自身のコピーボタンと重なりません。

    ```
    swift build --build-tests
    ```
    """

  private static let tableEnding = """
    表で終わる回答でも、右端の列の数字を覆いません。

    | 対象 | 件数 | 所要時間 |
    | --- | ---: | ---: |
    | `HarnessSelectionAndCopyTests` | 12 | 1.8 秒 |
    | `HarnessTextZoomTests` | 9 | 128.4 秒 |
    """

  init(size: NSSize, dark: Bool) throws {
    try super.init(flow: "harness_copy_flow", size: size, dark: dark)
  }

  func showExpandedLog() throws {
    let source = try XCTUnwrap(DesignSceneFixtures.harnessWorkGroupModel().previewSource)
    let entries = try XCTUnwrap(source.entriesBySession["s1"])
    show(entries: Array(entries.prefix(7)))
    let group = try XCTUnwrap(stream.displayedItems.workGroups.first)
    stream.toggleLogExpanded(group.id)
    stream.toggleLogExpanded(try XCTUnwrap(group.steps.first { $0.category == .edit }?.id))
    settle()
  }

  func showPermissionCard() {
    show(
      entries: [Self.human("差分を適用してください。")],
      inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()])
  }

  func showResponses() {
    show(entries: [
      Self.human("回答をコピーできるようにしてください。"),
      .message(text: Self.sentenceEnding),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 62_400))),
      Self.human("コードと表で終わる回答も確かめてください。"),
      .message(text: Self.codeEnding),
      .tool(
        HarnessToolEntry(
          id: "copy-test", title: "swift test --filter HarnessSelectionAndCopyTests",
          kind: "execute", status: .completed, content: [], output: "Executed 12 tests")),
      .message(text: Self.tableEnding),
      .model(
        HarnessModelEntry(
          result: .switched, requested: "claude-opus-4-6", current: "claude-opus-4-6",
          options: [], error: nil)),
    ])
  }

  func selectAcrossSeparator() throws {
    let body = try diffBody()
    XCTAssertTrue(window.makeFirstResponder(body))
    let text = body.string as NSString
    let start = text.range(of: "copySource").location
    let end = NSMaxRange(text.range(of: "let isTurnAnchor = false"))
    body.setSelectedRange(NSRange(location: start, length: end - start))
    settle()
  }

  func scrollDiffToTrailingEdge() throws {
    let body = try diffBody()
    let clip = try XCTUnwrap(body.enclosingScrollView?.contentView)
    let maxX = (clip.documentView?.frame.width ?? 0) - clip.bounds.width
    XCTAssertGreaterThan(maxX, 0, "表示幅を超える行がある")
    clip.scroll(to: NSPoint(x: maxX, y: clip.bounds.origin.y))
    clip.enclosingScrollView?.reflectScrolledClipView(clip)
    settle()
  }

  var pointOutsideResponses: NSPoint { NSPoint(x: 4, y: 4) }

  func pointInside(_ response: Response) throws -> NSPoint {
    let view = try XCTUnwrap(
      allViews(HarnessSelectableTextView.self, in: host).first {
        $0.string.hasPrefix(response.lastText)
      })
    return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
  }

  private func diffBody() throws -> HarnessSelectableTextView {
    try XCTUnwrap(
      allViews(HarnessSelectableTextView.self, in: host).first {
        $0.string.contains("let isTurnAnchor = false") && isFrontmost($0)
      })
  }

  private func isFrontmost(_ view: NSView) -> Bool {
    let visible = view.visibleRect
    let point = view.convert(NSPoint(x: visible.minX + 1, y: visible.minY + 1), to: nil)
    return !visible.isEmpty && window.contentView?.hitTest(point) === view
  }
}
