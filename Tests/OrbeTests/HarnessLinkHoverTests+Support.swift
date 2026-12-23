import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessMarkdownLink {
  var webURLString: String? {
    if case .web(let url) = self { url.absoluteString } else { nil }
  }
}

/// `HarnessLinkHoverTests` 全体で共有するマウント・フィクスチャ・ヒット矩形・イベント補助。
extension HarnessLinkHoverTests {
  struct HostedStreamFixture {
    let window: OrbeWindowFake
    let host: HarnessTabHostView
    let body: HarnessTabBody
    let stream: HarnessStreamModel
    let firstLinkView: HarnessInlineLinkTextView
    let secondLinkView: HarnessInlineLinkTextView
    let tableLinkView: HarnessInlineLinkTextView
  }

  struct WindowControllerHarnessFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let faces: GroupFacesView
    let host: HarnessTabHostView
    let stream: HarnessStreamModel
    let textView: HarnessInlineLinkTextView
  }

  func makeHostedHarnessStreamFixture() throws -> HostedStreamFixture {
    let host = HarnessTabHostView()
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: "/Users/demo/github/orbe", hostView: host, binding: .dormant)
    let stream = HarnessStreamModel(
      body: body, actions: .none, localization: LocalizationStore(language: .ja))
    host.streamModel = stream
    installSampleMarkdownPreview(into: stream)

    let hosting = NSHostingView(
      rootView: HarnessTabScreenView(model: stream)
        .environment(\.chromeTranslucency, ChromeTranslucency())
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessLinkHover, host.linkHoverController)
    )
    host.setContent(hosting)

    let size = NSSize(width: 920, height: 640)
    host.frame = NSRect(origin: .zero, size: size)
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    window.contentView = host
    flush(window)

    let linkViews = findAll(HarnessInlineLinkTextView.self, in: host).filter(\.hasLinks)
    let first = try XCTUnwrap(
      linkViews.first { !allHitRects(for: "https://example.com/composite", in: $0).isEmpty })
    let second = try XCTUnwrap(
      linkViews.first { !allHitRects(for: "https://example.com/second", in: $0).isEmpty })
    let tableView = try XCTUnwrap(
      linkViews.first { !allHitRects(for: "https://example.com/table-link", in: $0).isEmpty })
    return HostedStreamFixture(
      window: window, host: host, body: body, stream: stream,
      firstLinkView: first, secondLinkView: second, tableLinkView: tableView)
  }

  func makeWindowControllerHarnessFixture() throws -> WindowControllerHarnessFixture {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: workspacesFile())

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let wc = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        wc.finalizeHarnessForTermination()
        nextTurn()
      }
    }
    window.isKey = true

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    harnessTab.harnessBody?.cancelResumeTask()
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let host = body.hostView
    let stream = try XCTUnwrap(host.streamModel)
    let faces = harnessTab.group.view
    installSampleMarkdownPreview(into: stream)
    flush(window)

    let textView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/composite", in: $0).isEmpty
      })
    return WindowControllerHarnessFixture(
      window: window, controller: wc, faces: faces, host: host, stream: stream, textView: textView)
  }

  func installSampleMarkdownPreview(
    into stream: HarnessStreamModel,
    extraNote: String = "",
    screenMode: HarnessStreamScreenMode = .stream(banner: nil)
  ) {
    let tableRow = [
      "[表リンク](https://example.com/table-link)",
      "長めのセル項目データ_2",
      "長めのセル項目データ_3",
      "長めのセル項目データ_4",
      "長めのセル項目データ_5",
      "長めのセル項目データ_6",
    ].joined(separator: " | ")
    let markdown = """
      リンク複合テスト: [前 `code` 後](https://example.com/composite) \
      [左](https://example.com/same)[右](https://example.com/same) \
      [国際](https://例え.jp/テスト)\(extraNote)

      二段落目の [別リンク](https://example.com/second) です。

      | 列1 | 列2 | 列3 | 列4 | 列5 | 列6 |
      | --- | --- | --- | --- | --- | --- |
      | \(tableRow) |
      """
    let entriesS1: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "確認", shown: "確認")]),
      .thought(text: "リンクの確認手順を整理しました"),
      .message(text: markdown),
    ]
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-7", state: .idle),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "worker", roleSource: nil,
        model: "claude-sonnet-4-6", state: .idle),
    ]
    stream.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: screenMode,
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: ["s1": entriesS1, "s2": [.message(text: "子セッション本文")]],
      pendingBySession: [:],
      activeGroupsByParent: [:],
      inquiries: [],
      waitsBySession: [:],
      isLiveOverride: true,
      previewNow: Date(timeIntervalSinceReferenceDate: 1_000)
    )
    stream.reloadAll()
  }

  func codeChipRects(in textView: HarnessInlineLinkTextView) throws -> [NSRect] {
    let container = try XCTUnwrap(textView.textContainer)
    return textView.harnessLayoutManager.codeChipRects(
      in: container, origin: textView.textContainerOrigin)
  }

  func firstLinkHitRect(in textView: HarnessInlineLinkTextView) throws -> NSRect? {
    let container = try XCTUnwrap(textView.textContainer)
    return textView.harnessLayoutManager.linkHitRects(
      in: container, origin: textView.textContainerOrigin
    ).first?.rect
  }

  func hitRect(for url: String, in textView: HarnessInlineLinkTextView) throws
    -> HarnessTextLayoutManager.LinkHitRect
  {
    try XCTUnwrap(allHitRects(for: url, in: textView).first)
  }

  func allHitRects(for url: String, in textView: HarnessInlineLinkTextView)
    -> [HarnessTextLayoutManager.LinkHitRect]
  {
    guard let container = textView.textContainer else { return [] }
    return textView.harnessLayoutManager
      .linkHitRects(in: container, origin: textView.textContainerOrigin)
      .filter { $0.payload.target.previewURL == url }
  }

  func hitTestLocal(_ localPoint: NSPoint, in view: NSView) -> NSView? {
    view.hitTest(view.convert(localPoint, to: view.superview))
  }

  func allLineFragmentRects(in layoutManager: NSLayoutManager) -> [NSRect] {
    var result: [NSRect] = []
    let count = layoutManager.numberOfGlyphs
    var index = 0
    while index < count {
      var range = NSRange(location: 0, length: 0)
      let rect = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
      result.append(rect)
      index = NSMaxRange(range)
    }
    return result
  }

  func mountInlineTextView(
    markdown: String,
    width: CGFloat,
    baseFont: NSFont = Theme.Typography.harnessMdBody,
    lineHeight: CGFloat = Theme.Typography.harnessMdBodyLineHeight,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController? = nil
  ) throws -> (OrbeWindowFake, HarnessInlineLinkTextView) {
    let runs: [HarnessMarkdownInlineRun]
    switch HarnessMarkdown.blocks(markdown).first {
    case .paragraph(let r)?, .heading(_, let r)?: runs = r
    default: runs = [HarnessMarkdownInlineRun(markdown)]
    }
    return try mountInlineRuns(
      runs: runs, width: width, baseFont: baseFont, lineHeight: lineHeight,
      showsCaret: showsCaret, controller: controller)
  }

  func updateMountedInlineMarkdown(
    _ markdown: String,
    in window: OrbeWindowFake,
    width: CGFloat,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController?
  ) {
    let runs: [HarnessMarkdownInlineRun]
    switch HarnessMarkdown.blocks(markdown).first {
    case .paragraph(let r)?, .heading(_, let r)?: runs = r
    default: runs = [HarnessMarkdownInlineRun(markdown)]
    }
    updateMountedInlineRuns(
      runs, in: window, width: width, showsCaret: showsCaret, controller: controller)
  }

  func updateMountedInlineRuns(
    _ runs: [HarnessMarkdownInlineRun],
    in window: OrbeWindowFake,
    width: CGFloat,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController?
  ) {
    guard let hosting = window.contentView as? NSHostingView<AnyView> else { return }
    hosting.rootView = AnyView(
      HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: Theme.Typography.harnessMdBody,
        lineHeight: Theme.Typography.harnessMdBodyLineHeight,
        caret: showsCaret ? HarnessStreamingCaret(isStatic: true) : nil
      )
      .frame(width: width, alignment: .leading)
      .padding(10)
      .environment(\.harnessLinkHover, controller)
    )
    flush(window)
  }

  func mountInlineRuns(
    runs: [HarnessMarkdownInlineRun],
    width: CGFloat,
    baseFont: NSFont = Theme.Typography.harnessMdBody,
    lineHeight: CGFloat = Theme.Typography.harnessMdBodyLineHeight,
    showsCaret: Bool = false,
    controller: HarnessLinkHoverController? = nil
  ) throws -> (OrbeWindowFake, HarnessInlineLinkTextView) {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: width + 40, height: 240),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    let hosting = NSHostingView(
      rootView: AnyView(
        HarnessMarkdownInlineTextView(
          runs: runs,
          baseFont: baseFont,
          lineHeight: lineHeight,
          caret: showsCaret ? HarnessStreamingCaret(isStatic: true) : nil
        )
        .frame(width: width, alignment: .leading)
        .padding(10)
        .environment(\.harnessLinkHover, controller)
      )
    )
    hosting.frame = NSRect(x: 0, y: 0, width: width + 40, height: 240)
    window.contentView = hosting
    flush(window)
    let textView = try XCTUnwrap(findFirst(HarnessInlineLinkTextView.self, in: hosting))
    return (window, textView)
  }

  func sendHover(
    at rect: NSRect, in textView: HarnessInlineLinkTextView, window: OrbeWindowFake
  ) throws {
    try sendHover(
      atLocalPoint: NSPoint(x: rect.midX, y: rect.midY), in: textView, window: window)
  }

  func sendHover(
    atLocalPoint localPoint: NSPoint,
    in textView: HarnessInlineLinkTextView,
    window: OrbeWindowFake
  ) throws {
    let winPoint = textView.convert(localPoint, to: nil)
    window.pointer = winPoint
    textView.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: winPoint, in: window))
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType,
    at windowPoint: NSPoint,
    flags: NSEvent.ModifierFlags = [],
    clickCount: Int = 1,
    in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type,
        location: windowPoint,
        modifierFlags: flags,
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: type == .mouseMoved || type == .mouseExited ? 0 : clickCount,
        pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0
      ))
  }

  func makeEnterExitEvent(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
  }

  func visibleHoverText(_ host: HarnessTabHostView) -> String? {
    guard let overlay = host.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }

  func enclosingClipViews(of view: NSView) -> [NSClipView] {
    var result: [NSClipView] = []
    var current = view.superview
    while let node = current {
      if let scroll = node as? NSScrollView {
        result.append(scroll.contentView)
      }
      current = node.superview
    }
    return result
  }

  func findFirst<V: NSView>(_ type: V.Type, in root: NSView) -> V? {
    findAll(type, in: root).first
  }

  func findAll<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
    var result: [V] = []
    var queue: [NSView] = [root]
    while !queue.isEmpty {
      let current = queue.removeFirst()
      if let matched = current as? V {
        result.append(matched)
      }
      queue.append(contentsOf: current.subviews)
    }
    return result
  }
}
