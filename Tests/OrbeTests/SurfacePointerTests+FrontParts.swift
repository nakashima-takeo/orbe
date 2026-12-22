import AppKit
import Carbon.HIToolbox
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末に重ねた検索バー・補完の候補・補完の詳細カードの上のマウスの入力が、裏の端末へ届かないことを、実 libghostty + PTY で
/// 守る。
///
/// 壊れると何が起きるか。検索バーや候補の上で押す・スクロールするだけで、裏の端末のリンクが開く、クリップボードの文字列が
/// 貼り付く、端末アプリが操作される。押した後の打鍵が、検索欄や端末に届かなくなる。
extension SurfacePointerTests {
  /// 3 つの部品の上での全ボタンの押下と解放・左ドラッグ・スクロールは、端末アプリに届かない（露出した端末の上では、同じ操作が
  /// すべて届く）。押しても、フォーカスは持ち主に残る——補完なら端末、検索バーの余白なら検索欄。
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

  /// 補完の候補と、選択中の候補の詳細カードを出す。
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

  /// `point` の下のビューへ、全ボタンの押下と解放・左ドラッグ・スクロールを配り、続けて端末に打つ `a` より先に端末アプリへ
  /// 届いた報告を返す。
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
    // CGEvent から作るイベントはウィンドウを持たないので、AppKit が選ぶ相手（`hitTest`）へ直に渡す。
    let target = try XCTUnwrap(window.contentView?.hitTest(point))
    target.otherMouseDown(with: try middleButton(.otherMouseDown, at: point))
    target.otherMouseUp(with: try middleButton(.otherMouseUp, at: point))
    let scroll = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -3,
        wheel2: 0, wheel3: 0))
    target.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
    // 端末は、受けたスクロールを main の次の turn でまとめて送る。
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

  /// `locationInWindow` が `point` になる中ボタンのイベント。端末の外の位置にすると、libghostty が覚えるポインタの位置も
  /// 端末の外になり、続くスクロールは端末に届いても報告されない。
  private func middleButton(_ type: CGEventType, at point: NSPoint) throws -> NSEvent {
    let event = try XCTUnwrap(
      CGEvent(
        mouseEventSource: SyntheticInput.source, mouseType: type, mouseCursorPosition: .zero,
        mouseButton: .center))
    // CGEvent の位置は左上が原点。左上の点の `locationInWindow.y` が、左下を原点にした画面の高さになる。
    let top = try XCTUnwrap(NSEvent(cgEvent: event)).locationInWindow.y
    event.location = CGPoint(x: point.x, y: top - point.y)
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }
}
