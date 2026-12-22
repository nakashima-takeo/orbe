import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceLinkHoverEngineTests {
  struct PressCase {
    let label: String
    let point: NSPoint
    let flags: NSEvent.ModifierFlags
    let clicks: Int
  }

  struct CodeFixture {
    let surface: MetalTextSurface
    let stack: MetalSurfaceStack
    let window: PointerWindow
  }

  struct PairFixture {
    let host: RecordingHost
    let stack: MetalSurfaceStack
    let left: MetalTextSurface
    let right: MetalTextSurface
    let window: PointerWindow
  }

  struct PullRequestZonesFixture {
    let host: RecordingHost
    let stack: MetalSurfaceStack
    let surface: MetalTextSurface
    let overviewZone: DynamicLinkZone
    let commentZone: DynamicLinkZone
    let window: PointerWindow
    let getOverviewURL: () -> String
    let setOverviewURL: (String) -> Void
    var overviewURL: String { getOverviewURL() }
  }

  func assertZoneLinkInteractionsAndClears(
    at linkWin: NSPoint, offLink: NSPoint, view: MetalTextView, host: RecordingHost,
    window: PointerWindow
  ) throws {
    func armZoneHover() throws {
      view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: linkWin, flags: [], in: window))
      XCTAssertEqual(host.latestHoveredLink, "https://example.com/pr-comment")
    }

    try armZoneHover()
    view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: linkWin, flags: [], in: window))
    XCTAssertEqual(host.latestHoveredLink, "https://example.com/pr-comment", "リンク押下中は維持する")
    view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: linkWin, flags: [], in: window))

    try armZoneHover()
    view.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: linkWin, flags: [.control], in: window))
    XCTAssertNil(host.latestHoveredLink, "⌃ クリック押下で即消去する")

    try armZoneHover()
    view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: offLink, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "非リンク位置の押下で即消去する")
    view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: offLink, flags: [], in: window))

    try armZoneHover()
    view.mouseDragged(
      with: try makeMouseEvent(.leftMouseDragged, at: linkWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "ドラッグ開始で即消去する")

    try armZoneHover()
    _ = view.menu(for: try makeMouseEvent(.rightMouseDown, at: linkWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "右クリックメニュー要求で即消去する")

    try armZoneHover()
    view.mouseExited(with: try makeEnterExitEvent(.mouseExited, at: linkWin, in: window))
    XCTAssertNil(host.latestHoveredLink, "mouseExited で即消去する")

    try armZoneHover()
    view.isHidden = true
    XCTAssertNil(host.latestHoveredLink, "viewDidHide で即消去する")
    view.isHidden = false

    try armZoneHover()
    window.contentView = nil
    XCTAssertNil(host.latestHoveredLink, "デタッチ（viewWillMove(toWindow: nil)）で即消去する")
  }

  func makePairAndSelectablePictureFixture(leftText: String) -> PairFixture {
    let host = RecordingHost()
    let style = Self.style()
    let left = makeSurface(text: leftText, host: host, style: style)
    let right = makeSurface(text: "right plain text\n", host: host, style: style)
    var presentation = SurfacePresentation()
    presentation.showsMinimap = false
    left.surface.setPresentation(presentation, rows: SurfaceRows())
    right.surface.setPresentation(presentation, rows: SurfaceRows())
    let textZone = DynamicLinkZone {
      let styled = ZoneStyledText([
        ("overview title", ZoneTextStyle(font: NSFont.systemFont(ofSize: 12), color: .labelColor))
      ])
      return ZonePicture.single(
        height: 40, texts: [ZoneText.laid("title", styled, origin: CGPoint(x: 10, y: 24))])
    }
    let stack = MetalSurfaceStack(style: style, overview: .thumbs)
    stack.host = host
    let window = makePointerWindow(hosting: stack.view, width: 640, height: 320)
    window.contentView?.layoutSubtreeIfNeeded()
    stack.setSections(
      [
        StackSection(id: "overview", header: nil, body: .picture(textZone)),
        StackSection(
          id: "pair", header: nil, body: .pair(left: left.surface, right: right.surface)),
      ], layout: StackLayout(leftWidth: 320))
    stack.keySurface = left.surface
    window.makeFirstResponder(stack.view)
    stack.flush()
    addTeardownBlock { @MainActor in
      _ = (left.delegate, right.delegate)
      window.contentView = nil
      stack.close()
    }
    return PairFixture(
      host: host, stack: stack, left: left.surface, right: right.surface, window: window)
  }

  func makePullRequestZonesFixture() -> PullRequestZonesFixture {
    let host = RecordingHost()
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.host = host
    let window = makePointerWindow(hosting: stack.view, width: 500, height: 320)

    var overviewURL = "https://github.com/nakashima-takeo/orbe/pull/685"
    let overviewZone = DynamicLinkZone {
      ZonePicture.single(
        height: 60,
        elements: [
          .button(
            ZoneButton(
              id: "overview-link", frame: CGRect(x: 10, y: 10, width: 120, height: 24),
              linkPreview: overviewURL)),
          .button(
            ZoneButton(
              id: "overview-ui-btn", frame: CGRect(x: 150, y: 10, width: 100, height: 24),
              linkPreview: nil)),
        ])
    }

    let lines = (0..<30).map { "code line \($0)" }.joined(separator: "\n")
    let made = makeSurface(text: lines, host: host, style: Self.style())
    let commentZone = DynamicLinkZone {
      ZonePicture.single(
        height: 44,
        elements: [
          .button(
            ZoneButton(
              id: "comment-link", frame: CGRect(x: 10, y: 8, width: 120, height: 24),
              linkPreview: "https://example.com/pr-comment"))
        ])
    }
    var presentation = SurfacePresentation()
    presentation.showsMinimap = false
    var rows = SurfaceRows()
    rows.insertions = [RowInsertion(line: 1, content: .zone(commentZone))]
    made.surface.setPresentation(presentation, rows: rows)

    stack.setSections(
      [
        StackSection(id: "overview", header: nil, body: .picture(overviewZone)),
        StackSection(id: "diff", header: nil, body: .surface(made.surface)),
      ], layout: StackLayout())
    stack.keySurface = made.surface
    stack.flush()
    addTeardownBlock { @MainActor in
      _ = made.delegate
      window.contentView = nil
      stack.close()
    }
    return PullRequestZonesFixture(
      host: host, stack: stack, surface: made.surface, overviewZone: overviewZone,
      commentZone: commentZone, window: window,
      getOverviewURL: { overviewURL }, setOverviewURL: { overviewURL = $0 })
  }

  func makeCodeDocument(text: String, host: RecordingHost) -> CodeFixture {
    let style = Self.style()
    let made = makeSurface(text: text, host: host, style: style)
    let stack = MetalSurfaceStack(style: style, overview: .document)
    stack.host = host
    stack.setSections(
      [StackSection(id: "doc", header: nil, body: .surface(made.surface))], layout: .init())
    stack.keySurface = made.surface
    let window = makePointerWindow(hosting: stack.view, width: 640, height: 320)
    window.makeFirstResponder(stack.view)
    stack.flush()
    addTeardownBlock { @MainActor in
      _ = made.delegate
      window.contentView = nil
      stack.close()
    }
    return CodeFixture(surface: made.surface, stack: stack, window: window)
  }

  private func makeSurface(
    text: String, host: RecordingHost, style: TextSurfaceStyle
  ) -> (surface: MetalTextSurface, delegate: StaticContentDelegate) {
    let surface = MetalTextSurface(style: style, omittedLabel: { "\($0)" })
    let rope = TextRope(text)
    let delegate = StaticContentDelegate(
      content: SurfaceContent(text: rope, roles: RoleRuns(length: rope.length), version: 1))
    surface.delegate = delegate
    surface.host = host
    return (surface, delegate)
  }

  func makePointerWindow(hosting view: NSView, width: CGFloat, height: CGFloat) -> PointerWindow {
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let window = PointerWindow(
      contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.answersAsKey = true
    view.frame = rect
    window.contentView = view
    return window
  }

  func findURLPoint(in surface: MetalTextSurface, rawURL: String) -> CGPoint? {
    let y = surface.topInset - CGFloat(surface.scrollPosition.y) + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    for step in 0..<80 {
      let pt = CGPoint(x: startX + CGFloat(step) * 6, y: y)
      if surface.linkMatch(at: pt)?.raw == rawURL { return pt }
    }
    return nil
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, flags: NSEvent.ModifierFlags,
    clickCount: Int = 1, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: windowPoint, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
        pressure: 0))
  }

  func makeFlagsEvent(
    keyCode: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
  }

  func makeEnterExitEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
  }
}

@MainActor
final class StaticContentDelegate: TextSurfaceDelegate {
  let content: SurfaceContent
  init(content: SurfaceContent) { self.content = content }
  func surface(_ surface: any TextSurface, didChange edits: [TextEdit]) {}
  func surface(_ surface: any TextSurface, focusDidChange focused: Bool) {}
  func surfaceDidChangeViewport(_ surface: any TextSurface) {}
  func surfaceDidChangeSelection(_ surface: any TextSurface) {}
  func surfaceContent(_ surface: any TextSurface) -> SurfaceContent { content }
}

@MainActor
final class DynamicLinkZone: SurfaceZone {
  let build: () -> ZonePicture
  init(_ build: @escaping () -> ZonePicture) { self.build = build }
  func picture(width: CGFloat) -> ZonePicture { build() }
  func zone(_ event: ZoneEvent) {}
}
