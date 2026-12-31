import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessLinkHoverTests {
  func accessibleLinks(in view: NSTextView) -> [NSAccessibilityElement] {
    (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
      .filter { $0.accessibilityRole() == .link }
  }

  func accessibleLinksInNavigationOrder(in window: NSWindow) -> [NSAccessibilityElement] {
    var links: [NSAccessibilityElement] = []
    var visited: Set<ObjectIdentifier> = []
    func visit(_ object: NSObject) {
      guard visited.insert(ObjectIdentifier(object)).inserted else { return }
      if let element = object as? NSAccessibilityElement, element.accessibilityRole() == .link {
        links.append(element)
      }
      for case let child as NSObject in AXNode(raw: object).childrenInNavigationOrder {
        visit(child)
      }
    }
    visit(window)
    return links
  }

  func testAccessibilityExposesOneTextLinkPerMarkdownLinkInReadingOrder() throws {
    enableSwiftUIAccessibility()
    let same = "https://example.com/same"
    let bare = "https://example.com/auto"
    let markdown = """
      本文 [**前** `code` 後](https://例え.jp/テスト) [左](\(same))[右](\(same)) \
      \(bare) \(bare) [拒否](javascript:alert(1))
      """
    let (window, view) = try mountInlineTextView(markdown: markdown, width: 680)
    defer { window.contentView = nil }
    let links = accessibleLinks(in: view)
    let normalized = "https://xn--r8jz45g.jp/%E3%83%86%E3%82%B9%E3%83%88"
    XCTAssertEqual(
      links.compactMap { $0.accessibilityTitle() }, ["前 code 後", "左", "右", bare, bare])
    XCTAssertEqual(
      links.compactMap { $0.accessibilityURL()?.absoluteString },
      [normalized, same, same, bare, bare])
    XCTAssertEqual(Set(links.map(ObjectIdentifier.init)).count, 5)
    XCTAssertEqual(
      accessibleLinksInNavigationOrder(in: window).map(ObjectIdentifier.init),
      links.map(ObjectIdentifier.init))
    for link in links {
      XCTAssertTrue(link.isAccessibilityElement())
      XCTAssertTrue(link.isAccessibilityEnabled())
      XCTAssertEqual(link.accessibilitySubrole(), .textLink)
      XCTAssertEqual(
        link.accessibilityRoleDescription(), NSAccessibility.Role.link.description(with: .textLink))
      XCTAssertNil(link.accessibilityLabel())
      XCTAssertTrue(link.accessibilityParent() as? NSTextView === view)
      XCTAssertTrue(link.accessibilityWindow() as? NSWindow === window)
      XCTAssertTrue(link.accessibilityTopLevelUIElement() as? NSWindow === window)
      XCTAssertFalse(link.accessibilityFrame().isEmpty)
    }
    let composite = try XCTUnwrap(links.first)
    let hits = allHitRects(for: normalized, in: view)
    XCTAssertGreaterThanOrEqual(hits.count, 3)
    let chip = try XCTUnwrap(try codeChipRects(in: view).first)
    let padding = NSPoint(x: chip.minX + 1, y: chip.midY)
    let point = window.convertPoint(toScreen: view.convert(padding, to: nil))
    XCTAssertTrue(view.accessibilityHitTest(point) as? NSAccessibilityElement === composite)
    XCTAssertTrue(composite.accessibilityHitTest(point) as? NSAccessibilityElement === composite)
    let union = hits.reduce(NSRect.null) { $0.union($1.rect) }
    XCTAssertEqual(
      composite.accessibilityFrame(), window.convertToScreen(view.convert(union, to: nil)))
    let adjacent = allHitRects(for: same, in: view)
    XCTAssertEqual(adjacent.count, 2)
    for (hit, link) in zip(adjacent, links.dropFirst()) {
      let center = NSPoint(x: hit.rect.midX, y: hit.rect.midY)
      let screen = window.convertPoint(toScreen: view.convert(center, to: nil))
      XCTAssertTrue(view.accessibilityHitTest(screen) as? NSAccessibilityElement === link)
      XCTAssertTrue(link.accessibilityHitTest(screen) as? NSAccessibilityElement === link)
      XCTAssertNil(composite.accessibilityHitTest(screen))
    }
  }

  func testAccessibilityUsesDisplayedTextOrURLAndOmitsControlOnlyLinks() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let name = HarnessMarkdownLinkSpan(link: .web(url), id: 8)
    let controls = HarnessMarkdownLinkSpan(link: .web(url), id: 3)
    let mixed = HarnessMarkdownLinkSpan(link: .web(url), id: 4)
    let (window, view) = try mountInlineRuns(
      runs: [
        .init(" 前🔗", link: name), .init("・"), .init("後 ", link: name),
        .init("\n", link: .init(link: .web(url), id: 1)),
        .init("  ", link: .init(link: .web(url), id: 2)), .init("本文"),
        .init("\u{2028}", link: controls), .init("本文"), .init("\u{2029}", link: controls),
        .init("\n", link: mixed), .init("本文"), .init("末尾", link: mixed),
      ], width: 400)
    defer { window.contentView = nil }
    let links = accessibleLinks(in: view)
    XCTAssertEqual(
      links.compactMap { $0.accessibilityTitle() }, [" 前🔗後 ", url.absoluteString, "\n末尾"])
    XCTAssertEqual(links.count, 3)
  }

  func testAccessibilityOmitsMarkdownLinksContainingOnlyControlGlyphs() throws {
    let base = "https://example.com"
    let markdown = """
      [&#x2028;](\(base)/line)[&#x2029;](\(base)/paragraph)[&#xFFFC;](\(base)/object)\
      前[&#x20;](\(base)/space)後[&#x2028;詳細](\(base)/text)
      """
    let (window, view) = try mountInlineTextView(markdown: markdown, width: 400)
    defer { window.contentView = nil }
    XCTAssertEqual(view.string, "\u{2028}\u{2029}\u{FFFC}前 後\u{2028}詳細")
    let storage = try XCTUnwrap(view.textStorage)
    let links = accessibleLinks(in: view)
    for (index, path) in ["line", "paragraph", "object"].enumerated() {
      let payload = try XCTUnwrap(
        storage.attribute(.harnessLinkInstance, at: index, effectiveRange: nil)
          as? HarnessInlineLinkPayload)
      XCTAssertEqual(payload.target.previewURL, "\(base)/\(path)")
      XCTAssertTrue(allHitRects(for: "\(base)/\(path)", in: view).isEmpty)
    }
    XCTAssertEqual(links.count, 2)
    XCTAssertEqual(
      links.compactMap { $0.accessibilityURL()?.absoluteString }, ["\(base)/space", "\(base)/text"])
    XCTAssertEqual(
      links.compactMap { $0.accessibilityTitle() }, ["\(base)/space", "\u{2028}詳細"])
    XCTAssertTrue(links.allSatisfy { !$0.accessibilityFrame().isEmpty })
  }

  func testAccessibilityPressRequiresTheUncoveredTabFace() throws {
    let fixture = try makeWindowControllerHarnessFixture()
    let wc = fixture.controller
    let option = OptionHoldDriver(wc)
    let link = try XCTUnwrap(accessibleLinks(in: fixture.textView).first)
    var opened: [URL] = []
    fixture.host.linkHoverController.openURLHandler = { opened.append($0) }

    func assertDisabled(_ state: String) {
      XCTAssertFalse(link.isAccessibilityEnabled(), state)
      XCTAssertFalse(link.accessibilityPerformPress(), state)
      XCTAssertTrue(opened.isEmpty, state)
    }

    XCTAssertTrue(link.isAccessibilityEnabled())
    wc.showTabAddMenu()
    XCTAssertEqual(wc.presentedOverlay, .tabAddMenu)
    assertDisabled("タブ追加メニュー")
    wc.dismissPalette()
    XCTAssertTrue(link.isAccessibilityEnabled())

    wc.toggleEditorFace()
    XCTAssertEqual(fixture.faces.mode, .editor)
    assertDisabled("エディター面")
    option.hold()
    XCTAssertEqual(fixture.faces.mode, .peek)
    assertDisabled("⌥ 透かし")
    option.send([])
    wc.toggleEditorFace()

    XCTAssertEqual(fixture.faces.mode, .tab)
    fixture.window.isKey = false
    XCTAssertTrue(link.isAccessibilityEnabled())
    let sheet = NSWindow()
    fixture.window.beginSheet(sheet)
    assertDisabled("シート表示中")
    fixture.window.endSheet(sheet, returnCode: .cancel)

    XCTAssertTrue(accessibleLinks(in: fixture.textView).first === link)
    XCTAssertTrue(link.isAccessibilityEnabled())
    XCTAssertTrue(link.accessibilityPerformPress())
    XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/composite"])
  }

  func testAccessibilityPressCancelsPointerPressAndKeepsTextSelection() throws {
    let controller = HarnessLinkHoverController()
    var opened: [URL] = []
    controller.openURLHandler = { opened.append($0) }
    let (window, view) = try mountInlineTextView(
      markdown: "本文 [詳細](https://example.com/a) を参照", width: 400, controller: controller)
    defer { window.contentView = nil }
    let text = "本文 詳細 を参照"
    XCTAssertEqual(view.accessibilityRole(), .textArea)
    XCTAssertEqual(view.accessibilityValue(), text)
    XCTAssertTrue(try accessibilityReadableTexts(in: window).contains(text))
    XCTAssertTrue(window.makeFirstResponder(view))
    let range = (text as NSString).range(of: "本文 詳細")
    view.setSelectedRange(range)
    let rect = try XCTUnwrap(try firstLinkHitRect(in: view))
    let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    for pressesAccessibility in [false, true] {
      let condition = "AX 操作: \(pressesAccessibility)"
      opened.removeAll()
      try sendHover(at: rect, in: view, window: window)
      XCTAssertTrue(controller.activeOwner === view, condition)
      view.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, in: window))
      if pressesAccessibility {
        XCTAssertTrue(link.accessibilityPerformPress())
        XCTAssertNil(controller.activeLink)
        XCTAssertNil(view.harnessLayoutManager.hoveredLinkId)
      }
      XCTAssertEqual(
        opened.map(\.absoluteString), pressesAccessibility ? ["https://example.com/a"] : [],
        condition)
      view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: point, in: window))
      XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/a"], condition)
    }
    XCTAssertTrue(TestIsolation.openedExternally.isEmpty)
    XCTAssertTrue(window.firstResponder === view)
    XCTAssertEqual(view.accessibilitySelectedTextRange(), range)
    XCTAssertEqual(view.accessibilitySelectedText(), "本文 詳細")
    view.copy(nil)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "本文 詳細")
    XCTAssertNil(AppPasteboard.current.data(forType: .rtf))
  }

  func testAccessibilityPressCancelsPendingClickInAnotherParagraphWithOrWithoutHover() throws {
    let fixture = try makeHostedHarnessStreamFixture()
    let window = fixture.window
    defer {
      fixture.host.teardownLinkHover()
      window.contentView = nil
      fixture.stream.cancelBackgroundWork()
    }
    let controller = fixture.host.linkHoverController
    var opened: [URL] = []
    controller.openURLHandler = { opened.append($0) }
    let first = fixture.firstLinkView
    let firstURL = "https://example.com/composite"
    let secondURL = "https://example.com/second"
    let rect = try hitRect(for: firstURL, in: first).rect
    let point = first.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    let second = try XCTUnwrap(accessibleLinks(in: fixture.secondLinkView).first)
    XCTAssertFalse(first === fixture.secondLinkView)
    for (hover, pressesAccessibility) in [
      (false, false), (false, true), (true, false), (true, true),
    ] {
      let condition = "ホバー: \(hover)、AX 操作: \(pressesAccessibility)"
      opened.removeAll()
      if hover {
        try sendHover(at: rect, in: first, window: window)
        XCTAssertTrue(controller.activeOwner === first, condition)
      } else {
        XCTAssertNil(controller.activeOwner, condition)
      }
      first.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, in: window))
      if pressesAccessibility {
        XCTAssertTrue(second.accessibilityPerformPress(), condition)
        XCTAssertNil(controller.activeOwner, condition)
        XCTAssertNil(first.harnessLayoutManager.hoveredLinkId, condition)
      }
      XCTAssertEqual(
        opened.map(\.absoluteString), pressesAccessibility ? [secondURL] : [], condition)
      first.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: point, in: window))
      XCTAssertEqual(
        opened.map(\.absoluteString), [pressesAccessibility ? secondURL : firstURL], condition)
    }
    XCTAssertTrue(TestIsolation.openedExternally.isEmpty)
  }

  func testAccessibilityRetainsLinkAcrossBlinkingReducedMotionAndCaretEnd() throws {
    let blocks = HarnessMarkdown.blocks("[詳細](https://example.com/a)")
    let store = HarnessCodeHighlightStore()
    func content(showsCaret: Bool, reduceMotion: Bool, isStatic: Bool = false) -> some View {
      HarnessMarkdownView(
        blocks: blocks, highlightStore: store, showsStreamingCaret: showsCaret,
        isStaticPreview: isStatic
      )
      .environment(\._accessibilityReduceMotion, reduceMotion)
    }
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let host = NSHostingView(
      rootView: content(showsCaret: true, reduceMotion: false, isStatic: true))
    window.contentView = host
    defer { window.contentView = nil }
    flush(window)
    let view = try XCTUnwrap(findFirst(HarnessInlineLinkTextView.self, in: host))
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    XCTAssertTrue(view.harnessLayoutManager.isCaretVisible)
    XCTAssertNil(findFirst(VisibilityReaderView.self, in: host))
    for (showsCaret, reduceMotion) in [(true, false), (true, true), (false, true), (false, false)] {
      host.rootView = content(showsCaret: showsCaret, reduceMotion: reduceMotion)
      flush(window)
      XCTAssertTrue(view.window === window)
      XCTAssertTrue(accessibleLinks(in: view).first === link)
      XCTAssertEqual(
        findFirst(VisibilityReaderView.self, in: host) != nil, showsCaret && !reduceMotion)
      XCTAssertEqual(view.harnessLayoutManager.showsCaret, showsCaret)
      if reduceMotion {
        XCTAssertEqual(view.harnessLayoutManager.isCaretVisible, showsCaret)
      }
    }
  }

  func testInlineCaretScheduleBlinksOnlyDuringMotion() {
    let start = HarnessStreamingCaretClock.epoch
    let halfPeriod = HarnessStreamingCaretClock.halfPeriod
    let caret = HarnessStreamingCaret(isStatic: false)
    let blinking = HarnessMarkdownInlineTextView.CaretSchedule(caret: caret, reduceMotion: false)
    let dates = Array(blinking.entries(from: start, mode: .normal).prefix(3))
    XCTAssertEqual(
      dates,
      [start, start.addingTimeInterval(halfPeriod), start.addingTimeInterval(2 * halfPeriod)])
    XCTAssertEqual(dates.map { blinking.isVisible(at: $0) }, [true, false, true])

    let reduced = HarnessMarkdownInlineTextView.CaretSchedule(caret: caret, reduceMotion: true)
    XCTAssertEqual(Array(reduced.entries(from: start, mode: .normal).prefix(2)), [start])
    XCTAssertEqual(dates.map { reduced.isVisible(at: $0) }, [true, true, true])
    let stationary = HarnessMarkdownInlineTextView.CaretSchedule(
      caret: HarnessStreamingCaret(isStatic: true), reduceMotion: false)
    XCTAssertEqual(Array(stationary.entries(from: start, mode: .normal).prefix(2)), [start])
    XCTAssertEqual(dates.map { stationary.isVisible(at: $0) }, [true, true, true])
    for reduceMotion in [false, true] {
      let ended = HarnessMarkdownInlineTextView.CaretSchedule(
        caret: nil, reduceMotion: reduceMotion)
      XCTAssertEqual(Array(ended.entries(from: start, mode: .normal).prefix(2)), [start])
      XCTAssertEqual(dates.map { ended.isVisible(at: $0) }, [false, false, false])
    }
  }

  func testAccessibilityRetainsTheSameLinkAcrossStreamingCaretAndTextUpdates() throws {
    let source = "[詳細](https://example.com/a)"
    let (window, view) = try mountInlineTextView(markdown: source, width: 420, showsCaret: true)
    defer { window.contentView = nil }
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    for (markdown, caret) in [(source, true), (source + " 続き", true), (source + " 続き", false)] {
      updateMountedInlineMarkdown(
        markdown, in: window, width: 420, showsCaret: caret, controller: nil)
      XCTAssertTrue(view.window === window)
      XCTAssertEqual(view.harnessLayoutManager.showsCaret, caret)
      XCTAssertEqual(view.harnessLayoutManager.isCaretVisible, caret)
      XCTAssertTrue(accessibleLinks(in: view).first === link)
    }
    updateMountedInlineMarkdown(
      "前文🔗\n\(source) [次](https://example.com/b)", in: window, width: 420, controller: nil)
    let links = accessibleLinks(in: view)
    XCTAssertEqual(links.count, 2)
    XCTAssertTrue(links.first === link)
    let rect = try hitRect(for: "https://example.com/a", in: view).rect
    XCTAssertEqual(link.accessibilityFrame(), window.convertToScreen(view.convert(rect, to: nil)))
    let second = try XCTUnwrap(links.last)
    updateMountedInlineMarkdown(
      "[変更](https://example.com/a) [次](https://example.com/c)",
      in: window, width: 420, controller: nil)
    assertInvalidated(link)
    assertInvalidated(second)
    let current = try XCTUnwrap(accessibleLinks(in: view).last)
    XCTAssertTrue(current.accessibilityPerformPress())
    let url = try XCTUnwrap(URL(string: "https://example.com/c"))
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
    updateMountedInlineMarkdown("本文", in: window, width: 420, controller: nil)
    assertInvalidated(current)
    XCTAssertFalse(view.hasLinks)
    XCTAssertTrue(accessibleLinks(in: view).isEmpty)
    XCTAssertEqual(view.accessibilityValue(), "本文")
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
  }

  func assertInvalidated(
    _ link: NSAccessibilityElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertNil(link.accessibilityParent(), file: file, line: line)
    XCTAssertEqual(link.accessibilityFrame(), .zero, file: file, line: line)
    XCTAssertNil(link.accessibilityHitTest(.zero), file: file, line: line)
    XCTAssertFalse(link.isAccessibilityEnabled(), file: file, line: line)
    XCTAssertFalse(link.accessibilityPerformPress(), file: file, line: line)
  }
}
