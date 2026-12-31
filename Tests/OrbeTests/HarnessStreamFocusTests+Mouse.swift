import AppKit
import XCTest

@testable import Orbe

extension HarnessStreamFocusTests {
  func testDoubleClickTransfersSelectionOnlyWhenThePreviousResponderResigns() throws {
    let previous = ResignableTextView()
    let turn = HarnessUserTurnTextView()
    turn.string = "TextKit Swift"
    let window = directClickWindow(for: turn, previous: previous)
    let point = try clickPoint(for: (turn.string as NSString).range(of: "Swift"), in: turn)

    previous.allowsResigning = false
    deliverClick(at: point, in: window, clickCount: 2)
    XCTAssertTrue(window.firstResponder === previous)
    XCTAssertEqual(previous.selectedPlainText(), "回答")
    XCTAssertEqual(turn.selectedRange().length, 0)

    previous.allowsResigning = true
    deliverClick(at: point, in: window, clickCount: 2)
    XCTAssertTrue(window.firstResponder === turn)
    XCTAssertEqual(previous.selectedRange().length, 0)
    XCTAssertEqual(turn.selectedPlainText(), "Swift")
  }

  func testSingleLinkClickPreservesSelectionAndDoubleClickTransfersIt() throws {
    let previous = HarnessUserTurnTextView()
    let link = HarnessInlineLinkTextView()
    let url = try XCTUnwrap(URL(string: "https://example.com/"))
    let font = Theme.Typography.harnessMdBody
    let text = NSAttributedString(
      string: "Swift",
      attributes: [
        .font: font, .harnessLinkInstance: HarnessInlineLinkPayload(id: 0, target: .web(url)),
      ])
    link.applyContentIfNeeded(
      .init(
        attributedString: text, baseFont: font,
        lineHeight: font.pointSize * Theme.Typography.harnessMdBodyLineHeight,
        textMetrics: .standard,
        wrapMode: .wrapped, bleed: .zero, showsCaret: false, endsWithCodeChip: false))
    let window = directClickWindow(for: link, previous: previous)
    let point = try clickPoint(for: NSRange(location: 0, length: text.length), in: link)

    deliverClick(at: point, in: window)
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
    XCTAssertTrue(window.firstResponder === previous)
    XCTAssertEqual(previous.selectedPlainText(), "回答")
    XCTAssertEqual(link.selectedRange().length, 0)

    deliverClick(at: point, in: window, clickCount: 2)
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
    XCTAssertTrue(window.firstResponder === link)
    XCTAssertEqual(previous.selectedRange().length, 0)
    XCTAssertEqual(link.selectedPlainText(), "Swift")
  }

  func clickPoint(for range: NSRange, in view: HarnessSelectableTextView) throws -> NSPoint {
    let rect = try XCTUnwrap(view.searchMatchRect(for: range))
    return view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
  }

  private func directClickWindow(
    for target: HarnessSelectableTextView, previous: HarnessSelectableTextView
  ) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      DirectClickWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: [.borderless],
        backing: .buffered, defer: false))
    previous.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
    previous.string = "回答"
    target.frame = previous.frame.offsetBy(dx: 0, dy: previous.frame.height)
    window.contentView?.addSubview(previous)
    window.contentView?.addSubview(target)
    placeOffscreen(window)
    XCTAssertTrue(window.makeFirstResponder(previous))
    XCTAssertTrue(window.firstResponder === previous)
    previous.selectAll(nil)
    XCTAssertEqual(previous.selectedPlainText(), "回答")
    return window
  }
}

private final class ResignableTextView: HarnessSelectableTextView {
  var allowsResigning = true

  override func resignFirstResponder() -> Bool {
    allowsResigning && super.resignFirstResponder()
  }
}

private final class DirectClickWindow: OrbeWindowFake {
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown: contentView?.hitTest(event.locationInWindow)?.mouseDown(with: event)
    case .leftMouseUp: contentView?.hitTest(event.locationInWindow)?.mouseUp(with: event)
    default: super.sendEvent(event)
    }
  }
}
