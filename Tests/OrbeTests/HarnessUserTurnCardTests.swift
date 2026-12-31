import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessUserTurnCardTests: OrbeTestCase {
  private let spine = HarnessTurnSpineModel()

  func testAccessibilityExposesTheFullUserTurnIncludingTheSkill() throws {
    enableSwiftUIAccessibility()
    func assertPublished(_ expected: String, skill: String?, text: String) throws {
      let window = mount(NSHostingView(rootView: card(skill: skill, text: text)))
      let nodes = try accessibilityNodes(in: window, includingSubviews: false)
      let values = nodes.compactMap(\.stringValue)
      XCTAssertTrue(
        values.contains { $0.utf16.elementsEqual(expected.utf16) }, "\(expected) \(values)")
    }
    let body = "変更箇所 🚀\n確認項目"
    try assertPublished(body, skill: nil, text: body)
    try assertPublished("/review \(body)", skill: "/review", text: body)
    try assertPublished("/review", skill: "/review", text: "")
  }

  func testPromptAndFirstLineAlignAcrossTextSizesAndSkillStyles() throws {
    enableSwiftUIAccessibility()
    let body = "alpha ✳ 🚀\nhttps://example.com /etc/hosts"
    let cases: [(String?, String)] = [(nil, body), ("/review", body), ("/review", ""), (nil, "")]
    let host = NSHostingView(rootView: card(text: body))
    let window = mount(host)

    for percent in [80, 100, 200] {
      let metrics = HarnessTextMetrics(percent: percent)
      let reference = NSHostingView(
        rootView: FirstBaselineHeight {
          Text(verbatim: "❯").font(metrics.font(Theme.Typography.harnessUserPrompt)).fixedSize()
        })
      let promptBaseline = reference.fittingSize.height
      XCTAssertGreaterThan(promptBaseline, 0)
      for (skill, text) in cases {
        host.rootView = card(skill: skill, text: text, metrics: metrics)
        let nodes = try accessibilityNodes(in: window)
        let prompt = try XCTUnwrap(
          nodes.first {
            $0.role == .staticText && [$0.stringValue, $0.title, $0.label].contains("❯")
          })
        let turn = try XCTUnwrap(nodes.compactMap { $0.raw as? HarnessUserTurnTextView }.first)
        let expected = HarnessStreamItem.userTurnText(skill: skill, text: text)
        guard turn.string.utf16.elementsEqual(expected.utf16) else {
          XCTFail("\(percent)% \(expected)")
          continue
        }
        if expected.isEmpty {
          XCTAssertEqual(turn.bounds.height, 0)
          XCTAssertGreaterThan(prompt.frame.height, 0)
          continue
        }
        try assertAttributes(turn, skill: skill, text: text, metrics: metrics)
        let layout = turn.harnessLayoutManager
        layout.ensureLayout(for: try XCTUnwrap(turn.textContainer))
        let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let baseline = turn.textContainerOrigin.y + line.minY + layout.location(forGlyphAt: 0).y
        let baselineY = turn.convert(NSPoint(x: 0, y: baseline), to: nil).y
        let promptTop = window.convertFromScreen(prompt.frame).maxY
        XCTAssertEqual(
          promptTop - baselineY, promptBaseline, accuracy: 1, "\(percent)% \(expected)")
        let font = metrics.nsFont(Theme.Typography.harnessUserBody)
        XCTAssertEqual(line.height, font.pointSize * 1.5, accuracy: 0.01)
      }
    }
  }

  private func assertAttributes(
    _ view: HarnessUserTurnTextView, skill: String?, text: String, metrics: HarnessTextMetrics
  ) throws {
    let storage = try XCTUnwrap(view.textStorage)
    XCTAssertFalse(view.isAutomaticLinkDetectionEnabled)
    storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, _, _ in
      XCTAssertNil(attrs[.link])
      XCTAssertNil(attrs[.harnessLinkInstance])
    }
    if let skill {
      let end = skill.utf16.count + (text.isEmpty ? 0 : 1)
      for index in [0, end - 1] {
        let attrs = storage.attributes(at: index, effectiveRange: nil)
        XCTAssertEqual(attrs[.font] as? NSFont, metrics.nsFont(Theme.Typography.harnessUserSkill))
        XCTAssertEqual(attrs[.foregroundColor] as? NSColor, Theme.Color.accentBright)
      }
    }
    if !text.isEmpty {
      let attrs = storage.attributes(at: storage.length - text.utf16.count, effectiveRange: nil)
      XCTAssertEqual(attrs[.font] as? NSFont, metrics.nsFont(Theme.Typography.harnessUserBody))
      XCTAssertEqual(attrs[.foregroundColor] as? NSColor, Theme.Color.harnessUserTextStrong)
    }
  }
}

extension HarnessUserTurnCardTests {
  func testHomeSendStartsAtTheComposerTextTopAtEveryZoom() throws {
    let source = CGRect(x: 70, y: 280, width: 520, height: 140)
    let stream = CGRect(x: 20, y: 48, width: 820, height: 660)
    let host = NSHostingView(rootView: card(text: "alpha"))
    let window = mount(host)
    for percent in stride(from: 80, through: 200, by: 10) {
      let metrics = HarnessTextMetrics(percent: percent)
      host.rootView = card(text: "alpha", metrics: metrics)
      let turn = try textView(in: window)
      let rect = try XCTUnwrap(turn.searchMatchRect(for: NSRange(location: 0, length: 1)))
      let distance = HomeExitPart.stream.distance(from: source, to: stream, textMetrics: metrics)
      let font = metrics.nsFont(Theme.Typography.harnessComposerInput)
      let input = MessageLineLayout(
        lineHeight: metrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight), font: font)
      let inputTop = source.minY + Theme.Stroke.hairline + Theme.Layout.harnessComposerInputPadTop
      let turnTop =
        stream.minY + Theme.Layout.harnessStreamPadTop + Theme.Layout.harnessUserCardPadY
      XCTAssertEqual(
        turnTop + rect.minY + distance.height, inputTop + input.baseline - font.ascender,
        accuracy: 0.001, "\(percent)%")
    }
  }

  func testHomeSendDrawsTheScrolledInputAtTheTopOfTheVisibleStream() throws {
    let rowHeight = Theme.Layout.harnessComposerInputLineHeight
    XCTAssertNil(
      HomeExitTextState(motion: HomeExitMotion(elapsed: 0), textMetrics: .standard, skill: nil))
    for count in [9, 1_003] {
      let starts = [0, (count - 3) / 2, count - 3]
      var lines = Array(repeating: "WW", count: count)
      for (index, start) in starts.enumerated() {
        lines[start] = String(repeating: "W", count: 1 + index * 3)
        lines[start + 2] = "WWWWWWWWW"
      }
      let text = lines.joined(separator: "\n")
      let composer = try makeComposer(text: text, maxLines: 3)
      let host = NSHostingView(rootView: card(text: text))
      let window = mount(host)
      let turn = try textView(in: window)
      try scrollToBottom(of: turn, in: window)
      var visibleBounds: NSRect { turn.bounds.intersection(turn.visibleRect) }
      let top: CGFloat
      if count > 900 {
        XCTAssertGreaterThan(visibleBounds.minY, 900 * turn.targetLineHeight)
        top = visibleBounds.minY + HomeExitPart.userTextTop
      } else {
        XCTAssertEqual(visibleBounds, turn.bounds)
        top = 0
      }
      let first = NSRect(x: 0, y: top, width: turn.bounds.width, height: rowHeight)

      for start in starts {
        let input = try inputScroll(composer, first: start)
        host.rootView = card(text: text, motion: HomeExitMotion(elapsed: 0, inputScroll: input))
        XCTAssertTrue(try textView(in: window) === turn)
        for row in 0..<3 {
          let band = first.offsetBy(dx: 0, dy: CGFloat(row) * rowHeight)
          XCTAssertTrue(visibleBounds.contains(band))
          let expected = (lines[start + row] as NSString).size(
            withAttributes: [.font: turn.configuredBaseFont])
          let dirty = row == 1 ? band : turn.visibleRect
          XCTAssertEqual(
            try inkWidth(of: turn, in: band, dirtyRect: dirty), expected.width, accuracy: 2,
            "\(count) 行中の \(start + row + 1) 行目")
        }
        let below = first.offsetBy(dx: 0, dy: 3 * rowHeight)
        XCTAssertEqual(try inkWidth(of: turn, in: below), 0)
        if top > 0 {
          XCTAssertEqual(try inkWidth(of: turn, in: first.offsetBy(dx: 0, dy: -rowHeight)), 0)
        }
      }
      let input = try inputScroll(composer, first: 0)
      let elapsed = Theme.Motion.homeTextRiseDelay + Theme.Motion.homeTextRise / 4
      host.rootView = card(text: text, motion: HomeExitMotion(elapsed: elapsed, inputScroll: input))
      flush(window)
      let expanded = first.offsetBy(dx: 0, dy: 4 * rowHeight)
      XCTAssertGreaterThan(try inkWidth(of: turn, in: expanded), 0)
      let last = NSRect(
        x: 0, y: visibleBounds.maxY - rowHeight, width: turn.bounds.width, height: rowHeight)
      XCTAssertEqual(try inkWidth(of: turn, in: last), 0)

      let settled = HomeExitMotion(elapsed: Theme.Motion.homeExit, inputScroll: input)
      XCTAssertNil(HomeExitTextState(motion: settled, textMetrics: .standard, skill: nil))
      host.rootView = card(text: text, motion: settled)
      XCTAssertTrue(try textView(in: window) === turn)
    }
  }

  func testHomeSendAllowsWordSelectionAndCopyOnlyAfterTheTextSettles() throws {
    let text = "alpha\nB\nC\nbravo\nE\nF\nG\nH\nI"
    let composer = try makeComposer(text: text, maxLines: 6)
    let input = try inputScroll(composer, first: 3)
    let motion = HomeExitMotion(elapsed: 0, inputScroll: input)
    let host = NSHostingView(rootView: card(text: text, motion: motion))
    let window = mount(host)
    let turn = try textView(in: window)
    let rect = try XCTUnwrap(turn.searchMatchRect(for: NSRange(location: 1, length: 1)))
    let event = turn.mouseEvent(.rightMouseDown, at: NSPoint(x: rect.midX, y: rect.midY))
    let moving = host.hitTest(event.locationInWindow) as? HarnessUserTurnTextView
    XCTAssertNil(moving)
    XCTAssertNil(moving?.menu(for: event))
    XCTAssertEqual(turn.selectedRange().length, 0)

    let settled = HomeExitMotion(elapsed: Theme.Motion.homeExit, inputScroll: input)
    host.rootView = card(text: text, motion: settled)
    flush(window)
    let hit = try XCTUnwrap(host.hitTest(event.locationInWindow) as? HarnessUserTurnTextView)
    XCTAssertTrue(hit === turn)
    let menu = try XCTUnwrap(hit.menu(for: event))
    XCTAssertEqual(hit.selectedPlainText(), "alpha")
    let copy = try XCTUnwrap(
      menu.items.firstIndex { $0.title == hit.localization.string(.menuCopy) })
    menu.performActionForItem(at: copy)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "alpha")
  }

  func testHomeSendKeepsTheSecondLineAtTheTopAfterSkillSeparatorCombiningMarks() throws {
    let body = "\u{0301}\u{0301}A\nB\nCC\nDD\nEE\nFF\nGG"
    let text = "/review \(body)"
    let composer = try makeComposer(text: text, maxLines: 6)
    let input = try inputScroll(composer, first: 1)
    XCTAssertEqual(input.firstCharacter, (text as NSString).range(of: "B").location)
    let item = HarnessDeliveredItem(kind: .skill, summary: "/review", shown: text)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": [.delivered(items: [item])]])
    XCTAssertEqual(model.displayedItems.first?.kind, .userTurn(skill: "/review", text: body))
    let stream = HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
      .environment(\.homeExitMotion, HomeExitMotion(elapsed: 0, inputScroll: input))
    let window = mount(NSHostingView(rootView: stream))
    let turn = try textView(in: window)
    XCTAssertEqual(
      input.characterIndex(for: "/review"), (turn.string as NSString).range(of: "B").location)
    let band = NSRect(
      x: 0, y: 0, width: turn.bounds.width, height: Theme.Layout.harnessComposerInputLineHeight)
    let expected = ("B" as NSString).size(withAttributes: [.font: turn.configuredBaseFont])
    XCTAssertEqual(try inkWidth(of: turn, in: band), expected.width, accuracy: 2)
  }

  func testHomeSendKeepsTheFirstVisibleLineWhenOnlyTheLastTwoLinesWrap() throws {
    let height = Theme.Layout.harnessComposerInputLineHeight
    let tail = String(repeating: "終", count: 50)
    let marker = "WWWWWW"
    let lines = ["🚀", "W", "W", marker, "W", "W", "W", "W", "W", "W", tail, tail]
    let text = lines.joined(separator: "\n")
    let composer = try makeComposer(text: text, maxLines: 6)
    let input = try inputScroll(composer, first: 3)
    XCTAssertEqual(composer.bounds.height, 12 * height, accuracy: 1)
    XCTAssertEqual(input.visibleHeight, 6 * height, accuracy: 0.5)
    XCTAssertEqual(input.firstCharacter, (text as NSString).range(of: marker).location)

    let motion = HomeExitMotion(elapsed: 0, inputScroll: input)
    let window = mount(NSHostingView(rootView: card(text: text, motion: motion)))
    let turn = try textView(in: window)
    XCTAssertEqual(turn.bounds.height, 14 * turn.targetLineHeight, accuracy: 1)
    let band = NSRect(x: 0, y: 0, width: turn.bounds.width, height: height)
    let expected = (marker as NSString).size(withAttributes: [.font: turn.configuredBaseFont])
    XCTAssertEqual(try inkWidth(of: turn, in: band), expected.width, accuracy: 2)
  }

  func testHomeSendPreservesThePartialLineWhenFormattingTheSkillPrefix() throws {
    let wideLine = String(repeating: "前", count: 50)
    let text = "🚀\n\(wideLine)\nWWWWWW\nWW\nW\nW\nW\nW\nW\nW"
    let height = Theme.Layout.harnessComposerInputLineHeight
    let offset: CGFloat = 8
    for prefix in ["", "/review ", "  /review        "] {
      let composer = try makeComposer(text: prefix + text, maxLines: 6)
      let input = try inputScroll(composer, first: 2, offset: offset)
      XCTAssertEqual(input.firstCharacter, (prefix + "🚀\n\(wideLine)\n").utf16.count)
      let motion = HomeExitMotion(elapsed: 0, inputScroll: input)
      let window = mount(
        NSHostingView(rootView: card(skill: "/review", text: text, motion: motion)))
      let turn = try textView(in: window)
      XCTAssertEqual(turn.bounds.height, 11 * turn.targetLineHeight, accuracy: 1)
      let band = NSRect(x: 0, y: height - offset, width: turn.bounds.width, height: height)
      let expected = ("WW" as NSString).size(withAttributes: [.font: turn.configuredBaseFont])
      XCTAssertEqual(try inkWidth(of: turn, in: band), expected.width, accuracy: 2, prefix)
    }
  }

  private func scrollToBottom(of view: NSView, in window: NSWindow) throws {
    let scroll = try XCTUnwrap(view.enclosingScrollView)
    let document = try XCTUnwrap(scroll.documentView)
    let clip = scroll.contentView
    let bottom = max(0, document.frame.height - clip.bounds.height)
    clip.scroll(to: NSPoint(x: 0, y: bottom))
    scroll.reflectScrolledClipView(clip)
    flush(window)
  }

  private func makeComposer(text: String, maxLines: Int) throws -> MessageTextView {
    let focus = HarnessFocusCoordinator()
    let height = Theme.Layout.harnessComposerInputLineHeight
    let field = HarnessComposerTextField(
      text: text, programmaticSerial: 0, discardUndo: true, placeholder: "", isEditable: true,
      maxLines: maxLines,
      metrics: .init(
        font: Theme.Typography.harnessComposerInput, height: height, lineHeight: height,
        leading: 0, trailing: 0),
      focusCoordinator: focus, focusSlot: .composer, onWindowAttached: { _ in },
      onUserTextChange: { _ in }, onCompositionChange: { _ in }, onCommit: {},
      onKeyCommand: { _ in false }
    )
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxHeight: .infinity)
    _ = mount(NSHostingView(rootView: field), width: 700)
    let input = try XCTUnwrap(focus.composerTextView)
    let layout = try XCTUnwrap(input.layoutManager)
    layout.ensureLayout(for: try XCTUnwrap(input.textContainer))
    return input
  }

  private func inputScroll(
    _ input: MessageTextView, first: Int, offset: CGFloat = 0
  ) throws -> HomeInputScroll {
    let scroll = try XCTUnwrap(input.enclosingScrollView)
    let top = CGFloat(first) * Theme.Layout.harnessComposerInputLineHeight + offset
    scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
    scroll.reflectScrolledClipView(scroll.contentView)
    XCTAssertEqual(scroll.contentView.bounds.minY, top, accuracy: 0.5)
    let snapshot = try XCTUnwrap(HomeInputScroll(input))
    XCTAssertEqual(snapshot.offsetInLine, offset, accuracy: 0.5)
    return snapshot
  }

  private func inkWidth(
    of view: HarnessUserTurnTextView, in band: NSRect, dirtyRect: NSRect? = nil
  ) throws -> CGFloat {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(ceil(band.width)),
        pixelsHigh: Int(ceil(band.height)),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
    context.clear(CGRect(origin: .zero, size: bitmap.size))
    context.translateBy(x: 0, y: band.maxY)
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    view.draw(dirtyRect ?? band)
    for x in (0..<bitmap.pixelsWide).reversed() {
      for y in 0..<bitmap.pixelsHigh {
        if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.1 {
          return CGFloat(x + 1)
        }
      }
    }
    return 0
  }
}

extension HarnessUserTurnCardTests {
  private func card(
    skill: String? = nil, text: String, metrics: HarnessTextMetrics = .standard,
    motion: HomeExitMotion = .settled
  ) -> some View {
    ScrollView(.vertical) {
      HarnessUserTurnCardView(
        itemId: "u1", skill: skill, text: text, spine: spine, isStaticPreview: true
      )
      .padding(.top, Theme.Layout.harnessStreamPadTop)
    }
    .environment(\.homeExitMotion, motion)
    .environment(\.harnessTextMetrics, metrics)
    .frame(width: 600, height: 300)
  }

  private func mount(_ host: NSView, width: CGFloat = 600) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: width, height: 300), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = host
    flush(window)
    return window
  }

  private func textView(in window: NSWindow) throws -> HarnessUserTurnTextView {
    try XCTUnwrap(
      accessibilityNodes(in: window).compactMap { $0.raw as? HarnessUserTurnTextView }.first)
  }
}

private struct FirstBaselineHeight: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let dimensions = subviews[0].dimensions(in: .unspecified)
    return CGSize(width: dimensions.width, height: dimensions[.firstTextBaseline])
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {}
}
