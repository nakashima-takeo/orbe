import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 利用者の操作が並びへ届く入口の一覧（数えるもの → `SurfaceStackDelegate.stackDidReceiveUserInput`）。
extension SurfaceStackRevealedTests {
  struct Operation {
    let name: String
    /// 変換中に届く。
    var composing = false
    let run: @MainActor (Scene) throws -> Void
  }

  /// view が受ける出来事と、並びの外で受けた操作。
  var events: [Operation] {
    [
      Operation(name: "スクロール") {
        let event = try XCTUnwrap(
          CGEvent(
            scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
            wheel1: -1, wheel2: 0, wheel3: 0))
        $0.stack.place.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
      },
      Operation(name: "押下") { [self] in
        try mouse($0.b, .leftMouseDown, at: CGPoint(x: 400, y: 50))
        try mouse($0.b, .leftMouseUp, at: CGPoint(x: 400, y: 50))
      },
      Operation(name: "IME が使う押下", composing: true) { [self] in
        try mouse($0.b, .leftMouseDown, at: CGPoint(x: 400, y: 50))
      },
      Operation(name: "右クリック") {
        let view = $0.stack.place.view
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(CGPoint(x: 400, y: 50), to: nil),
            modifierFlags: [], timestamp: CACurrentMediaTime(),
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
        _ = view.menu(for: event)
      },
      Operation(name: "打鍵") { [self] in
        try key($0.b, String(UnicodeScalar(NSRightArrowFunctionKey)!))
      },
      Operation(name: "⌘ の付いたキー") {
        XCTAssertTrue(
          $0.stack.place.view.performKeyEquivalent(with: try Self.commandKey("d", $0)),
          "前提: 面が処理する")
      },
      Operation(name: "IME が使う ⌘ の付いたキー", composing: true) {
        XCTAssertTrue(
          $0.stack.place.view.offerKeyEquivalentToInputMethod(try Self.commandKey("b", $0)),
          "前提: IME が使う")
      },
      Operation(name: "並びの外で受けた操作") { $0.stack.userDidInput() },
    ]
  }

  private static func commandKey(_ characters: String, _ scene: Scene) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: CACurrentMediaTime(),
        windowNumber: scene.stack.place.view.window?.windowNumber ?? 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
        keyCode: 0))
  }

  /// `keyDown` を通らずに焦点の面へ届くコマンド——メインメニューの編集の項目（⌘X など、キーで選んでも同じ）・⌘.・サービス。
  var commands: [Operation] {
    let selectors: [(String, Selector)] = [
      ("カット", #selector(NSText.cut(_:))), ("コピー", #selector(NSText.copy(_:))),
      ("ペースト", #selector(NSText.paste(_:))), ("取り消す", Selector(("undo:"))),
      ("やり直す", Selector(("redo:"))), ("すべてを選択", #selector(NSResponder.selectAll(_:))),
      ("中止", #selector(NSResponder.cancelOperation(_:))),
      ("1 行のスクロール", #selector(NSResponder.scrollLineDown(_:))),
    ]
    return selectors.map { name, selector in
      Operation(name: name) {
        XCTAssertTrue($0.stack.place.view.tryToPerform(selector, with: nil), "前提: 面が受ける")
      }
    } + [
      Operation(name: "サービスへ渡す") {
        let view = $0.stack.place.view
        _ = view.writeSelection(to: view.pasteboard, types: [.string])
      },
      Operation(name: "サービスから受ける") {
        let view = $0.stack.place.view
        XCTAssertTrue(view.readSelection(from: view.pasteboard), "前提: 面が受ける")
      },
    ]
  }

  /// ほかのアプリから運んだ物のドロップと、運ぶ間に端へ寄せた自動のスクロール。
  var drops: [Operation] {
    [
      Operation(name: "文字のドロップ") {
        let drag = Self.drag($0, y: try $0.top(of: "b") + 9)
        XCTAssertTrue($0.stack.place.view.performDragOperation(drag), "前提: 本文が受ける")
      },
      Operation(name: "ファイルのドロップ") {
        let host = RecordingHost()
        $0.b.surface.host = host
        let board = $0.stack.place.view.pasteboard
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/a.txt") as NSURL])
        let drag = Self.drag($0, y: try $0.top(of: "b") + 9)
        XCTAssertTrue($0.stack.place.view.performDragOperation(drag), "前提: 本文が受ける")
        XCTAssertEqual(host.openedFiles.count, 1, "前提: 載せる側へ開かせる")
      },
      Operation(name: "運ぶ物を端へ寄せた自動のスクロール") {
        let drag = Self.drag($0, y: 598)
        _ = $0.stack.place.view.draggingEntered(drag, now: 1)
        _ = $0.stack.place.view.draggingUpdated(drag, now: 1.1)
      },
    ]
  }

  private static func drag(_ scene: Scene, y: Double) -> FakeDraggingInfo {
    let view = scene.stack.place.view
    return FakeDraggingInfo(
      at: view.convert(CGPoint(x: 200, y: y), to: nil), pasteboard: view.pasteboard,
      operations: .copy)
  }

  /// 打鍵を通らない IME の入力（候補窓のクリック・絵文字の一覧など）。
  var inputMethodCalls: [Operation] {
    let calls: [(String, IMECall)] = [
      ("文字の入力", .insert("x")),
      ("範囲を指した削除", .insert("", replacement: NSRange(location: 0, length: 1))),
      ("変換の開始", .mark("か")),
    ]
    let composingCalls: [(String, IMECall)] = [
      ("変換の続き", .mark("かな")), ("変換中の文字の入力", .insert("仮")), ("変換の確定", .unmark),
    ]
    let operation = { (name: String, call: IMECall, composing: Bool) in
      Operation(name: name, composing: composing) { call.send(to: $0.stack.place.view) }
    }
    return calls.map { operation($0, $1, false) } + composingCalls.map { operation($0, $1, true) }
  }

  /// 面 b で変換を始める。IME は、押下と ⌘ の付いたキーを使い、変換を終えさせられる間に文字を返す。
  func compose(_ scene: Scene) {
    let context = fakeInputMethod(scene.b)
    context.consumes = true
    context.onDiscard = { IMECall.insert("か").send(to: $0) }
    IMECall.mark("か").send(to: scene.stack.place.view)
  }
}

/// 並びの受け手へ届いた利用者の操作を数える。
@MainActor
final class UserInputRecorder: SurfaceStackDelegate {
  private(set) var count = 0

  func stackDidReceiveUserInput(_ stack: any SurfaceStack) { count += 1 }
  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {}
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {}
}
