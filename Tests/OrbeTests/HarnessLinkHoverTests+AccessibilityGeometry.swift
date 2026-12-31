import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessLinkHoverTests {
  func testWrappedAccessibilityLinkHitsEachLineAndExcludesEmptyCorners() throws {
    let url = "https://example.com/wrapped"
    let label = String(repeating: "折り返し", count: 6)
    let markdown = "本文 [\(label)](\(url)) 結び"
    let (window, view) = try mountInlineTextView(markdown: markdown, width: 160)
    defer { window.contentView = nil }
    let hits = allHitRects(for: url, in: view)
    XCTAssertGreaterThan(hits.count, 1)
    let first = try XCTUnwrap(hits.first?.rect)
    let union = hits.reduce(NSRect.null) { $0.union($1.rect) }
    let corner = NSPoint(x: (union.minX + first.minX) / 2, y: first.midY)
    XCTAssertLessThan(corner.x, first.minX)
    XCTAssertTrue(union.contains(corner))
    let gap = window.convertPoint(toScreen: view.convert(corner, to: nil))
    let point = window.convertPoint(
      toScreen: view.convert(
        NSPoint(x: first.midX, y: first.midY), to: nil))
    let link = try XCTUnwrap(view.accessibilityHitTest(point) as? NSAccessibilityElement)
    XCTAssertEqual(link.accessibilityTitle(), label)
    XCTAssertEqual(accessibleLinks(in: view).count, 1)
    XCTAssertTrue(accessibleLinks(in: view).first === link)
    XCTAssertEqual(link.accessibilityFrame(), window.convertToScreen(view.convert(union, to: nil)))
    XCTAssertTrue(view.accessibilityHitTest(gap) as? NSTextView === view)
    XCTAssertNil(link.accessibilityHitTest(gap))
    for hit in hits {
      let center = NSPoint(x: hit.rect.midX, y: hit.rect.midY)
      let screen = window.convertPoint(toScreen: view.convert(center, to: nil))
      XCTAssertTrue(view.accessibilityHitTest(screen) as? NSAccessibilityElement === link)
      XCTAssertTrue(link.accessibilityHitTest(screen) as? NSAccessibilityElement === link)
    }

    let initial = link.accessibilityFrame()
    window.setFrameOrigin(NSPoint(x: window.frame.minX + 30, y: window.frame.minY + 60))
    XCTAssertNotEqual(link.accessibilityFrame().origin, initial.origin)
    XCTAssertEqual(link.accessibilityFrame(), window.convertToScreen(view.convert(union, to: nil)))
    updateMountedInlineMarkdown(markdown, in: window, width: 80, controller: nil)
    XCTAssertTrue(accessibleLinks(in: view).first === link)
    let wrapped = allHitRects(for: url, in: view)
    XCTAssertGreaterThan(wrapped.count, hits.count)
    let resized = wrapped.reduce(NSRect.null) { $0.union($1.rect) }
    XCTAssertEqual(
      link.accessibilityFrame(), window.convertToScreen(view.convert(resized, to: nil)))
  }

  func testAccessibilityLinkFrameFollowsTextZoomAndStreamFocusScope() throws {
    let url = "https://example.com/zoom"
    let blocks = HarnessMarkdown.blocks("本文 [参照先](\(url))")
    let store = HarnessCodeHighlightStore()
    func body(percent: Int, scope: String) -> some View {
      HarnessMarkdownView(blocks: blocks, highlightStore: store)
        .environment(\.harnessTextMetrics, HarnessTextMetrics(percent: percent))
        .harnessStreamFocusScope(HarnessStreamFocusScope(itemId: scope))
    }
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 160),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let host = NSHostingView(rootView: body(percent: 100, scope: "first"))
    window.contentView = host
    defer { window.contentView = nil }
    flush(window)
    let view = try XCTUnwrap(findFirst(HarnessInlineLinkTextView.self, in: host))
    XCTAssertEqual(view.streamFocusScope?.itemId, "first")
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    let initial = link.accessibilityFrame()
    host.rootView = body(percent: 140, scope: "second")
    flush(window)
    XCTAssertEqual(view.streamFocusScope?.itemId, "second")
    XCTAssertTrue(accessibleLinks(in: view).first === link)
    XCTAssertGreaterThan(link.accessibilityFrame().height, initial.height)
    let rect = try hitRect(for: url, in: view).rect
    XCTAssertEqual(link.accessibilityFrame(), window.convertToScreen(view.convert(rect, to: nil)))
  }

  func testAccessibilityHitTestingClipsBothAxesButAllowsOffscreenPress() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com/scroll"))
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 180, height: 100),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let clip = NSClipView(frame: window.frame)
    window.contentView = clip
    defer { window.contentView = nil }
    let view = HarnessInlineLinkTextView()
    view.frame = NSRect(x: 0, y: 0, width: 520, height: 420)
    view.applyContentIfNeeded(linkContent(.web(url)))
    clip.documentView = view
    clip.scroll(to: .zero)
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    let rect = try XCTUnwrap(try firstLinkHitRect(in: view))
    let initial = link.accessibilityFrame()
    for origin in [NSPoint(x: 200, y: 0), NSPoint(x: 0, y: 180), .zero] {
      clip.scroll(to: origin)
      let frame = window.convertToScreen(view.convert(rect, to: nil))
      XCTAssertEqual(link.accessibilityFrame(), frame)
      let point = NSPoint(x: frame.midX, y: frame.midY)
      let parentHit = view.accessibilityHitTest(point) as? NSAccessibilityElement
      let childHit = link.accessibilityHitTest(point) as? NSAccessibilityElement
      if origin == .zero {
        XCTAssertEqual(frame, initial)
        XCTAssertTrue(parentHit === link)
        XCTAssertTrue(childHit === link)
      } else {
        XCTAssertNotEqual(frame.origin, initial.origin)
        XCTAssertNil(parentHit)
        XCTAssertNil(childHit)
        XCTAssertTrue(link.isAccessibilityEnabled())
        XCTAssertTrue(link.accessibilityPerformPress())
      }
    }
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url), .url(url)])
  }

  func testAccessibilityBuildsLinksOnDemandAndDisablesDetachedLinks() throws {
    let view = HarnessInlineLinkTextView()
    let url = try XCTUnwrap(URL(string: "https://example.com/link"))
    let content = linkContent(.web(url))
    XCTAssertTrue(view.applyContentIfNeeded(content))
    XCTAssertTrue(view.hasLinks)
    XCTAssertNil(view.linkAccessibilityElements)
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    XCTAssertFalse(view.applyContentIfNeeded(content))
    XCTAssertTrue(accessibleLinks(in: view).first === link)
    XCTAssertEqual(link.accessibilityFrame(), .zero)
    XCTAssertFalse(link.isAccessibilityEnabled())
    XCTAssertFalse(link.accessibilityPerformPress())

    view.applyContentIfNeeded(linkContent(nil))
    assertInvalidated(link)
    XCTAssertTrue(accessibleLinks(in: view).isEmpty)
    view.applyContentIfNeeded(content)
    XCTAssertNil(view.linkAccessibilityElements)
    let next = try XCTUnwrap(accessibleLinks(in: view).first)
    XCTAssertFalse(next === link)
    XCTAssertTrue(TestIsolation.openedExternally.isEmpty)
  }

  func testAccessibilityLinkLifecycleOnResolutionHidingAndDetachment() throws {
    let view = HarnessInlineLinkTextView()
    view.frame = NSRect(x: 0, y: 0, width: 320, height: 100)
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false))
    let root = try XCTUnwrap(window.contentView)
    root.addSubview(view)
    defer { window.contentView = nil }
    view.applyContentIfNeeded(linkContent(nil))
    XCTAssertFalse(view.hasLinks)
    XCTAssertTrue(accessibleLinks(in: view).isEmpty)
    let file = HarnessInlineLinkTarget.file(path: "/work/a.swift", position: nil)
    XCTAssertTrue(view.applyContentIfNeeded(linkContent(file)))
    XCTAssertTrue(view.hasLinks)
    let fileLink = try XCTUnwrap(accessibleLinks(in: view).first)
    XCTAssertFalse(fileLink.isAccessibilityEnabled())
    XCTAssertFalse(fileLink.accessibilityPerformPress())
    let url = try XCTUnwrap(URL(string: "https://example.com/lifecycle"))
    view.applyContentIfNeeded(linkContent(.web(url)))
    assertInvalidated(fileLink)
    let link = try XCTUnwrap(accessibleLinks(in: view).first)
    let frame = link.accessibilityFrame()
    let point = NSPoint(x: frame.midX, y: frame.midY)
    XCTAssertTrue(link.accessibilityHitTest(point) as? NSAccessibilityElement === link)
    root.isHidden = true
    XCTAssertFalse(link.isAccessibilityEnabled())
    XCTAssertEqual(link.accessibilityFrame(), .zero)
    XCTAssertNil(link.accessibilityHitTest(point))
    XCTAssertFalse(view.accessibilityHitTest(point) is NSAccessibilityElement)
    XCTAssertFalse(link.accessibilityPerformPress())
    root.isHidden = false
    XCTAssertTrue(link.isAccessibilityEnabled())
    XCTAssertEqual(link.accessibilityFrame(), frame)
    view.removeFromSuperview()
    assertInvalidated(link)
    root.addSubview(view)
    assertInvalidated(link)
    let current = try XCTUnwrap(accessibleLinks(in: view).first)
    XCTAssertFalse(current === link)
    XCTAssertTrue(current.accessibilityPerformPress())
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
  }

  func testLinkBoundsAreLimitedToTheRequestedLinesAndValidCharacterRanges() throws {
    let url = "https://example.com/lines"
    let (window, view) = try mountInlineTextView(markdown: "前文🔗\n[詳細](\(url))", width: 320)
    defer { window.contentView = nil }
    let hit = try hitRect(for: url, in: view)
    let container = try XCTUnwrap(view.textContainer)
    let content = view.string as NSString
    func bounds(_ range: NSRange) -> NSRect? {
      view.harnessLayoutManager.boundingRectForLink(
        id: hit.payload.id, inCharacterRange: range, in: container, origin: view.textContainerOrigin
      )
    }
    XCTAssertEqual(bounds(content.range(of: "詳細")), hit.rect)
    XCTAssertNil(bounds(content.range(of: "前文")))
    XCTAssertNil(bounds(NSRange(location: 0, length: 0)))
    XCTAssertNil(bounds(NSRange(location: -1, length: 1)))
    XCTAssertNil(bounds(NSRange(location: content.length, length: 1)))
    XCTAssertNil(bounds(NSRange(location: NSNotFound, length: 1)))
  }

  private func linkContent(
    _ target: HarnessInlineLinkTarget?
  ) -> HarnessSelectableTextView.ContentConfiguration {
    let font = Theme.Typography.harnessMdBody
    var attributes: [NSAttributedString.Key: Any] = [.font: font]
    if let target {
      attributes[.harnessLinkInstance] = HarnessInlineLinkPayload(id: 0, target: target)
    }
    return .init(
      attributedString: NSAttributedString(string: "a.swift", attributes: attributes),
      baseFont: font, lineHeight: font.pointSize * Theme.Typography.harnessMdBodyLineHeight,
      textMetrics: .standard, wrapMode: .wrapped, bleed: .zero, showsCaret: false,
      endsWithCodeChip: false)
  }
}
