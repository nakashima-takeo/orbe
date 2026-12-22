import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// diff の複数行選択と横スクロール、回答のコピーボタン（非表示 → ポインタを載せて表示 → コピー直後）の視覚 flow。
/// 実 `WindowController` と実 `HarnessTabHostView` の上で Dark / Light の対を撮る。
extension DesignFlowSnapshotTests {
  func testHarnessCopyFlow() throws {
    enableSwiftUIAccessibility()
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessCopyFlowStage(size: NSSize(width: 920, height: 720), dark: dark)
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

      stage.showResponse()
      stage.movePointer(to: stage.pointOutsideResponse)
      try stage.capture(index: 3, label: "response_idle", dir: dir)
      stage.movePointer(to: try stage.pointInsideResponse())
      try stage.capture(index: 4, label: "response_hover", dir: dir)
      try pressResponseCopyButton(in: stage.window)
      XCTAssertEqual(
        AppPasteboard.current.string(forType: .string), HarnessCopyFlowStage.response)
      try stage.capture(index: 5, label: "response_copied", dir: dir)
    }
  }

  /// 画面のいちばん上の回答のコピーボタンを押す。
  private func pressResponseCopyButton(in window: NSWindow) throws {
    let title = L10n.string(.harnessCopyResponse, .ja)
    let frames = try accessibilityNodes(in: window)
      .filter { $0.role == .button && $0.label == title }.map(\.frame)
    let frame = try XCTUnwrap(frames.max { $0.midY < $1.midY })
    deliverClick(
      at: window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), in: window)
    flush(window)
  }
}

@MainActor
private final class HarnessCopyFlowStage: HarnessWindowShotStage {
  static let response = """
    回答のコピーは、画面上の 1 つの回答を単位にします。

    ```
    swift test --filter HarnessSelectionAndCopyTests
    ```

    最終行が右端まで届く回答では、ポインタを載せている間だけボタンが末尾の数文字に重なります。普段は何も重ならず、行間も変わりません。コピー直後の印もボタンと同じ位置に出て、回答の文章そのものは少しも動きません。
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

  func showResponse() {
    show(entries: [
      Self.human("回答をコピーできるようにしてください。"),
      .message(text: Self.response),
      Self.human("次の発話です。"),
      .message(text: "次の回答です。"),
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

  var pointOutsideResponse: NSPoint { NSPoint(x: 4, y: 4) }

  func pointInsideResponse() throws -> NSPoint {
    let view = try responseParagraph()
    return view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
  }

  private func diffBody() throws -> HarnessSelectableTextView {
    try XCTUnwrap(
      allViews(HarnessSelectableTextView.self, in: host).first {
        $0.string.contains("let isTurnAnchor = false") && isFrontmost($0)
      })
  }

  /// 画面から外れた行のビューは階層に残りうるので、見えている点のヒットテストで実際に当たるビューだけを対象にする。
  private func isFrontmost(_ view: NSView) -> Bool {
    let visible = view.visibleRect
    let point = view.convert(NSPoint(x: visible.minX + 1, y: visible.minY + 1), to: nil)
    return !visible.isEmpty && window.contentView?.hitTest(point) === view
  }

  private func responseParagraph() throws -> HarnessInlineLinkTextView {
    try XCTUnwrap(
      allViews(HarnessInlineLinkTextView.self, in: host).first {
        $0.string.hasPrefix("最終行が右端まで")
      })
  }
}
