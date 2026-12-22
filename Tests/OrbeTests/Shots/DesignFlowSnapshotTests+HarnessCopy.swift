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
      try stage.capture(index: 0, label: "log_diff_selected", dark: dark, dir: dir)
      try stage.scrollDiffToTrailingEdge()
      try stage.capture(index: 1, label: "log_diff_scrolled", dark: dark, dir: dir)

      stage.showPermissionCard()
      try stage.selectAcrossSeparator()
      try stage.capture(index: 2, label: "card_diff_selected", dark: dark, dir: dir)

      stage.showResponse()
      stage.movePointer(to: stage.pointOutsideResponse)
      try stage.capture(index: 3, label: "response_idle", dark: dark, dir: dir)
      stage.movePointer(to: try stage.pointInsideResponse())
      try stage.capture(index: 4, label: "response_hover", dark: dark, dir: dir)
      try pressResponseCopyButton(in: stage.window)
      XCTAssertEqual(
        AppPasteboard.current.string(forType: .string), HarnessCopyFlowStage.response)
      try stage.capture(index: 5, label: "response_copied", dark: dark, dir: dir)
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
private final class HarnessCopyFlowStage {
  static let response = """
    回答のコピーは、画面上の 1 つの回答を単位にします。

    ```
    swift test --filter HarnessSelectionAndCopyTests
    ```

    最終行が右端まで届く回答では、ポインタを載せている間だけボタンが末尾の数文字に重なります。普段は何も重ならず、行間も変わりません。コピー直後の印もボタンと同じ位置に出て、回答の文章そのものは少しも動きません。
    """

  let window: OrbeWindowFake
  private let controller: WindowController
  private let host: HarnessTabHostView
  private let stream: HarnessStreamModel

  init(size: NSSize, dark: Bool) throws {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = appearance
    controller = WindowController(window: window)
    window.contentView?.appearance = appearance
    window.isKey = true

    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let harnessTab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
    harnessTab.harnessBody?.cancelResumeTask()
    host = try XCTUnwrap(harnessTab.harnessBody?.hostView)
    stream = try XCTUnwrap(host.streamModel)
  }

  func tearDown() {
    host.teardownLinkHover()
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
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

  /// SwiftUI の onHover は、本物と同じく SwiftUI のホスティングビューが受けるポインタイベントで動く。
  func movePointer(to windowPoint: NSPoint) {
    window.pointer = windowPoint
    guard let content = window.contentView, let event = pointerEvent(at: windowPoint) else {
      return XCTFail("ポインタイベントを作れない")
    }
    for view in allViews(NSView.self, in: content)
    where String(describing: type(of: view)).hasPrefix("NSHostingView<") {
      view.mouseExited(with: event)
      view.mouseEntered(with: event)
      view.mouseMoved(with: event)
    }
    settle()
  }

  func capture(index: Int, label: String, dark: Bool, dir: URL) throws {
    let target = try XCTUnwrap(window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(format: "harness_copy_flow_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  private func show(entries: [HarnessEntry], inquiries: [HarnessInquiry] = []) {
    stream.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": entries],
      pendingBySession: [:],
      activeGroupsByParent: [:],
      inquiries: inquiries,
      waitsBySession: [:],
      previewNow: DesignSceneFixtures.designOpenedAt,
      workingLocation: DesignSceneFixtures.harnessWorkingLocation())
    stream.reloadAll()
    settle()
  }

  private static func human(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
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

  private func allViews<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
    ([root as? V].compactMap { $0 }) + root.subviews.flatMap { allViews(type, in: $0) }
  }

  private func pointerEvent(at windowPoint: NSPoint) -> NSEvent? {
    NSEvent.mouseEvent(
      with: .mouseMoved, location: windowPoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
  }

  private func settle() {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    window.contentView?.layoutSubtreeIfNeeded()
  }
}
