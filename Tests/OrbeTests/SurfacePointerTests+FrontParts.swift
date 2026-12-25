import AppKit
import Carbon.HIToolbox
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SurfacePointerTests {
  @MainActor
  func testMouseInputOnSearchBarAndCompletionNeverReachesTheTerminal() throws {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let dump = try dump(.mouseReport, window: window)
    window.isKey = true
    placeOffscreen(window)
    window.contentView?.layoutSubtreeIfNeeded()
    let surface = try XCTUnwrap(dump.tab.surface)
    XCTAssertTrue(window.makeFirstResponder(surface))

    let exposed = try mouseReports(
      in: dump, pokingAt: surface.convert(NSPoint(x: 20, y: 20), to: nil))
    for (input, report) in [
      ("左の押下", "<0;\\d+;\\d+M"), ("左の解放", "<0;\\d+;\\d+m"), ("左ドラッグ", "<32;\\d+;\\d+M"),
      ("右の押下", "<2;\\d+;\\d+M"), ("右の解放", "<2;\\d+;\\d+m"),
      ("中の押下", "<1;\\d+;\\d+M"), ("中の解放", "<1;\\d+;\\d+m"), ("スクロール", "<6[45];\\d+;\\d+M"),
    ] {
      XCTAssertNotNil(
        exposed.range(of: report, options: .regularExpression),
        "対の肯定: 露出した端末の上の\(input)は、続けて打つ文字より先に届く: \(exposed.debugDescription)")
    }

    let (choices, card) = try showCompletion(on: surface)
    for (name, part) in [("補完の候補", choices), ("補完の詳細カード", card)] {
      XCTAssertEqual(try mouseReports(in: dump, pokingAt: part.centerInWindow), "", name)
      XCTAssertTrue(window.firstResponder === surface, "\(name)を押しても、端末がフォーカスを保つ")
    }

    surface.showSearch()
    let bar = try XCTUnwrap(surface.searchBar)
    pumpMain(until: { window.firstResponder is NSTextView }, "検索欄にフォーカスが入る")
    window.contentView?.layoutSubtreeIfNeeded()
    let margin = bar.convert(NSPoint(x: 2, y: bar.bounds.midY), to: nil)
    XCTAssertEqual(try mouseReports(in: dump, pokingAt: margin), "", "検索バー")
    XCTAssertTrue(window.firstResponder is NSTextView, "検索バーの余白を押しても、検索欄がフォーカスを保つ")
  }

  @MainActor
  private func showCompletion(on surface: SurfaceView) throws -> (choices: NSView, card: NSView) {
    let controller = CompletionController(translucency: ChromeTranslucency())
    controller.update(
      buffer: "git ",
      result: CompletionResult(
        choices: ["add", "commit"].map {
          CompletionChoice(value: $0, description: "説明", insertValue: nil, type: "subcommand")
        }, replaceLength: 0, query: "", commandPath: ["git"]), replaceStart: 4, replaceEnd: 4)
    controller.frame = NSRect(origin: NSPoint(x: 100, y: 200), size: controller.preferredSize)
    surface.addSubview(controller)
    surface.completion = controller
    PhysicalKey(
      keyCode: kVK_DownArrow, characters: "\u{F701}", unmodified: "\u{F701}", modifiers: []
    ).type(into: surface)
    surface.window?.contentView?.layoutSubtreeIfNeeded()
    return (controller, try XCTUnwrap(surface.completionCard))
  }

  @MainActor
  private func mouseReports(in dump: TtyDumpTab, pokingAt point: NSPoint) throws -> String {
    let surface = try XCTUnwrap(dump.tab.surface)
    let window = try XCTUnwrap(surface.window)
    let dragged = NSPoint(x: point.x + 20, y: point.y)
    for (type, location) in [
      (NSEvent.EventType.leftMouseDown, point), (.leftMouseDragged, dragged),
      (.leftMouseUp, dragged), (.rightMouseDown, point), (.rightMouseUp, point),
    ] {
      window.sendEvent(NSEvent.mouse(type, at: location, in: window))
    }
    let target = try XCTUnwrap(window.contentView?.hitTest(point))
    target.otherMouseDown(with: try middleButton(.otherMouseDown, at: point))
    target.otherMouseUp(with: try middleButton(.otherMouseUp, at: point))
    let scroll = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -3,
        wheel2: 0, wheel3: 0))
    target.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
    nextTurn()

    PhysicalKey.a.type(into: surface)
    var received = ""
    while !received.hasSuffix(TtyDumpTab.hex("a")) { received += try XCTUnwrap(dump.next()) }
    let bytes = stride(from: 0, to: received.count, by: 2).compactMap { offset -> UInt8? in
      let start = received.index(received.startIndex, offsetBy: offset)
      return UInt8(received[start...].prefix(2), radix: 16)
    }
    return String(try XCTUnwrap(String(bytes: bytes, encoding: .utf8)).dropLast())
  }

  private func middleButton(_ type: CGEventType, at point: NSPoint) throws -> NSEvent {
    let event = try XCTUnwrap(
      CGEvent(
        mouseEventSource: SyntheticInput.source, mouseType: type, mouseCursorPosition: .zero,
        mouseButton: .center))
    let top = try XCTUnwrap(NSEvent(cgEvent: event)).locationInWindow.y
    event.location = CGPoint(x: point.x, y: top - point.y)
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }
}
