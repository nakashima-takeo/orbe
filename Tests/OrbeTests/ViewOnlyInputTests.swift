import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ViewOnlyInputTests: OrbeTestCase {
  private struct Input {
    let name: String
    let expected: String
    let send: (ScreenInWindow) throws -> Void

    init(_ name: String, _ expected: String, _ send: @escaping (ScreenInWindow) throws -> Void) {
      self.name = name
      self.expected = expected
      self.send = send
    }
  }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
    try stageViewOnlyConfig()
  }

  func testTypedAndPastedInputTakesControlAndReachesTheTerminal() throws {
    try useUserConfig("keybind = super+j=text:orbe\n")
    Ghostty.pasteboard.clearContents()
    Ghostty.pasteboard.setString("貼り付け", forType: .string)
    let inputs = [
      Input("文字", "a") { PhysicalKey.a.type(into: $0.view) },
      Input("⌘←", "\u{1}") { Self.command(kVK_LeftArrow, "\u{f702}").type(into: $0.view) },
      Input("⌘→", "\u{5}") { Self.command(kVK_RightArrow, "\u{f703}").type(into: $0.view) },
      Input("⌘⌫", "\u{15}") { Self.command(kVK_Delete, "\u{7f}").type(into: $0.view) },
      Input("利用者の割り当て", "orbe") { Self.command(kVK_ANSI_J, "j").type(into: $0.view) },
      Input("⌘V", "貼り付け") { Self.command(kVK_ANSI_V, "v").type(into: $0.view) },
      Input("中クリック", "貼り付け") { try Self.click(.center, at: $0.point(column: 2, row: 2), in: $0) },
      Input("変換の確定とドロップ", "日本") {
        $0.view.insertText("日本", replacementRange: NSRange(location: 0, length: 0))
      },
      Input("参照の入力", "参照") { $0.view.surface?.paste("参照") },
    ]
    for input in inputs {
      let screen = screenInWindow()

      try input.send(screen)

      pumpMain(
        until: { screen.control.before + screen.control.after == input.expected },
        "\(input.name): \(screen.host.input.debugDescription)")
      XCTAssertEqual(screen.control.takes, 1, input.name)
      XCTAssertEqual(screen.control.before, "", input.name)
    }
  }

  func testTypedInputTakesControlEvenWhenTheScreenIsInControl() throws {
    Ghostty.pasteboard.clearContents()
    Ghostty.pasteboard.setString("貼り付け", forType: .string)
    let grid = TerminalGrid(columns: 20, rows: 5, isInControl: true, controller: nil)
    for isAdditional in [true, false] {
      let screen = screenInWindow(
        isAdditional: isAdditional, output: "\u{1b}[?1004h\u{1b}[?2004hready", grid: grid)
      screen.window.isKey = true
      pumpMain(until: { screen.host.input.contains("\u{1b}[I") }, "フォーカスを知らせる")
      XCTAssertEqual(screen.control.takes, 0, "利用者が打っていない入力")

      PhysicalKey.a.type(into: screen.view)
      Self.command(kVK_ANSI_V, "v").type(into: screen.view)
      try Self.click(.center, at: screen.point(column: 2, row: 2), in: screen)

      let paste = ["\u{1b}[200~", "貼り付け", "\u{1b}[201~"]
      let expected: [ScreenMessage] = (["a"] + paste + paste).flatMap { text in
        [ScreenMessage.takeControl, .input(Array(text.utf8))]
      }
      pumpMain(
        until: { Array(screen.host.requests.suffix(expected.count)) == expected },
        "\(screen.host.requests)")
    }
  }

  func testTheOnlyScreenSendsNothingMoreUntilAnotherScreenTakesControl() throws {
    let screen = screenInWindow(isAdditional: false, grid: nil)
    PhysicalKey.a.type(into: screen.view)
    pumpMain(until: { screen.host.input == "a" }, screen.host.input.debugDescription)
    XCTAssertEqual(screen.control.takes, 0)
    XCTAssertFalse(screen.host.requests.contains(.gridReceived))

    PhysicalKey.a.type(into: screen.view)
    for isInControl in [false, true] {
      screen.host.send(
        .grid(.init(columns: 20, rows: 5, isInControl: isInControl, controller: nil)))
    }
    pumpMain(until: { screen.host.requests.contains(.gridReceived) }, "知らせを受け取ったと返す")
    PhysicalKey.a.type(into: screen.view)
    pumpMain(until: { screen.host.input == "aaa" }, screen.host.input.debugDescription)

    let requests = screen.host.requests.filter { request in
      if case .input = request { return true }
      return [.takeControl, .gridReceived].contains(request)
    }
    let input = ScreenMessage.input(Array("a".utf8))
    XCTAssertEqual(requests, [input, input, .gridReceived, .takeControl, input])
  }

  func testTheMainScreenConfirmsTheGridEvenWhenItIsAppliedLate() {
    let screen = screenInWindow(isAdditional: false, grid: nil, resumeLimit: .nanoseconds(0))
    PhysicalKey.a.type(into: screen.view)
    screen.host.send(.grid(ScreenInWindow.grid))
    pumpMain(until: { screen.host.requests.contains(.gridReceived) }, "知らせを受け取ったと返す")

    let isInput = { (request: ScreenMessage) in
      if case .input = request { true } else { request == .gridReceived }
    }
    XCTAssertEqual(
      screen.host.requests.filter(isInput), [.input(Array("a".utf8)), .gridReceived])
  }

  func testInputTypedBeforeAnAdditionalScreenKnowsTheGridTakesControl() {
    let screen = ScreenInWindow(
      connectedPair(), isAdditional: true, output: "ready", grid: nil,
      afterHistoryDelay: HostScreen.afterHistoryDelay)
    addTeardownBlock { screen.close() }

    PhysicalKey.a.type(into: screen.view)

    pumpMain(until: { screen.host.input == "a" }, screen.host.input.debugDescription)
    XCTAssertEqual(screen.control.takes, 1)
    XCTAssertEqual(screen.control.before, "")
  }

  func testInputThatIsNeitherTypedNorPastedDoesNotTakeControl() throws {
    let screen = screenInWindow(output: "\u{1b}[?1000h\u{1b}[?1006h\u{1b}[=11;1uready")
    let view = screen.view
    screen.window.isKey = true
    let x = PhysicalKey(keyCode: kVK_ANSI_X, characters: "x", unmodified: "x", modifiers: [])
    let inputs = [
      Input("修飾キーだけ", "\u{1b}[57441") { screen in
        for flags in [NSEvent.ModifierFlags.shift, []] {
          screen.view.flagsChanged(with: try Self.flagsChanged(kVK_Shift, flags, in: screen.window))
        }
      },
      Input("キーを離す", "\u{1b}[120;1:3u") {
        $0.view.keyUp(with: x.event(.keyUp, in: $0.window))
      },
      Input("クリック", "\u{1b}[<0;2;2m") {
        try Self.click(.left, at: $0.point(column: 2, row: 2), in: $0)
      },
      Input("スクロール", "\u{1b}[<64;2;2M") {
        try Self.scroll(at: $0.point(column: 2, row: 2), in: $0)
      },
    ]
    for input in inputs {
      try input.send(screen)
      pumpMain(
        until: { screen.host.input.contains(input.expected) },
        "\(input.name): \(screen.host.input.debugDescription)")
    }
    Self.command(kVK_ANSI_A, "a").type(into: view)
    Self.command(kVK_ANSI_C, "c").type(into: view)
    XCTAssertEqual(Ghostty.pasteboard.string(forType: .string), screen.text)
    view.setMarkedText(
      "にほ", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.surface?.send(
      SurfaceKeyInput(
        keycode: UInt32(kVK_ANSI_X), text: "x", unshiftedCodepoint: 0x78, mods: GHOSTTY_MODS_NONE,
        consumedMods: GHOSTTY_MODS_NONE),
      action: GHOSTTY_ACTION_PRESS, composing: true)
    view.unmarkText()
    let size = screen.gridSize
    view.surface?.changeFontSize("increase_font_size:1")
    XCTAssertEqual(screen.gridSize, size)

    view.keyDown(with: x.event(.keyDown, in: screen.window))

    pumpMain(
      until: { screen.control.after == "\u{1b}[120u" }, screen.host.input.debugDescription)
    XCTAssertEqual(screen.control.takes, 1)
  }

  func testTheMarginIsOutsideTheTerminal() throws {
    let screen = screenInWindow(output: "\u{1b}[?1003h\u{1b}[?1006hready")
    let view = screen.view
    screen.window.isKey = true
    let inside = try XCTUnwrap(view.surface?.sizeInsideMargin)
    XCTAssertLessThan(inside.width, view.bounds.width)
    let margin = NSPoint(x: view.bounds.width - 5, y: 5)
    let corner = screen.point(column: 20, row: 5)
    screen.window.makeFirstResponder(nil)

    view.mouseMoved(with: .mouse(.mouseMoved, at: margin, in: screen.window))
    for button in [CGMouseButton.left, .right, .center] {
      try Self.click(button, at: margin, in: screen)
    }
    try Self.scroll(at: margin, in: screen)
    nextTurn()
    try Self.send(.leftMouseDown, at: margin, in: screen)
    try Self.send(.leftMouseDragged, at: corner, in: screen)
    try Self.send(.leftMouseUp, at: corner, in: screen)
    XCTAssertTrue(screen.window.firstResponder === view)
    view.mouseMoved(with: .mouse(.mouseMoved, at: corner, in: screen.window))
    try Self.send(.leftMouseDown, at: corner, in: screen)
    try Self.send(.leftMouseDragged, at: margin, in: screen)
    try Self.send(.leftMouseUp, at: margin, in: screen)

    pumpMain(until: { screen.host.input.hasSuffix("m") }, screen.host.input.debugDescription)
    XCTAssertTrue(
      screen.host.input.hasPrefix("\u{1b}[<35;20;5M\u{1b}[<0;20;5M"),
      screen.host.input.debugDescription)
    XCTAssertEqual(screen.host.input.components(separatedBy: "\u{1b}[<0;").count, 3)
  }

  func testAViewOnlyScreenReportsNoFocusUntilItIsInControl() throws {
    let screen = screenInWindow(output: "\u{1b}[?1004hready")
    screen.window.isKey = true
    screen.window.isKey = false
    screen.window.isKey = true
    PhysicalKey.a.type(into: screen.view)
    pumpMain(until: { screen.control.takes == 1 }, "操作を引き継ぐ")
    XCTAssertFalse(screen.host.input.contains("\u{1b}[I"), screen.host.input.debugDescription)

    screen.host.send(.grid(.init(columns: 20, rows: 5, isInControl: true, controller: nil)))

    pumpMain(until: { screen.control.after.hasSuffix("\u{1b}[I") }, "フォーカスを知らせる")
  }

  private static func command(_ code: Int, _ text: String) -> PhysicalKey {
    PhysicalKey(keyCode: code, characters: text, unmodified: text, modifiers: .command)
  }

  private static func flagsChanged(
    _ code: Int, _ flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
  }

  private static func click(
    _ button: CGMouseButton, at point: NSPoint, in screen: ScreenInWindow
  ) throws {
    let types: [CGEventType] =
      switch button {
      case .left: [.leftMouseDown, .leftMouseUp]
      case .right: [.rightMouseDown, .rightMouseUp]
      default: [.otherMouseDown, .otherMouseUp]
      }
    for type in types { try send(type, button, at: point, in: screen) }
  }

  // ウィンドウの番号が無いイベントの位置は、画面の左下を原点とする。
  private static func send(
    _ type: CGEventType, _ button: CGMouseButton = .left, at point: NSPoint,
    in screen: ScreenInWindow
  ) throws {
    let event = try XCTUnwrap(
      CGEvent(
        mouseEventSource: SyntheticInput.source, mouseType: type,
        mouseCursorPosition: try onDisplay(point), mouseButton: button
      ).flatMap(NSEvent.init(cgEvent:)))
    switch type {
    case .leftMouseDown: screen.view.mouseDown(with: event)
    case .leftMouseDragged: screen.view.mouseDragged(with: event)
    case .leftMouseUp: screen.view.mouseUp(with: event)
    case .rightMouseDown: screen.view.rightMouseDown(with: event)
    case .rightMouseUp: screen.view.rightMouseUp(with: event)
    case .otherMouseDown: screen.view.otherMouseDown(with: event)
    default: screen.view.otherMouseUp(with: event)
    }
  }

  private static func scroll(at point: NSPoint, in screen: ScreenInWindow) throws {
    let event = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: 1,
        wheel2: 0, wheel3: 0))
    event.location = try onDisplay(point)
    screen.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
  }

  private static func onDisplay(_ point: NSPoint) throws -> CGPoint {
    CGPoint(x: point.x, y: try XCTUnwrap(NSScreen.screens.first).frame.height - point.y)
  }
}
