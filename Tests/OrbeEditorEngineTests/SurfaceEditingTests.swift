import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorEngine

/// 面の編集と undo——打鍵・キー・⌘Z / ⌘⇧Z が文書の写しと undo に正しく載る。壊れると打鍵が文書に届かない、⌘Z の
/// まとまりが VS Code と違う、保存や外部変更の前の打鍵まで戻る、遠くの undo で本文が空になる、配り先が古い選択を読む。
@MainActor
final class SurfaceEditingTests: EngineTestCase {
  /// 打鍵・Enter・⌫ は macOS のキー割り当てを通って文書に届く。
  func testKeysEditTheDocument() throws {
    let opened = try open("let a = 1\n")
    _ = host(opened)
    opened.surface.selectedRange = NSRange(location: 9, length: 0)
    try key(opened, "2")
    try key(opened, "\r", keyCode: 36)
    try key(opened, "x")
    try key(opened, "\u{7f}", keyCode: 51)
    XCTAssertEqual(text(opened.document), "let a = 12\n\n")
    XCTAssertEqual(opened.surface.caretLocation, 11)
    try key(
      opened, String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.option, .function], keyCode: 123)
    XCTAssertEqual(opened.surface.caretLocation, 8, "⌥← は前の行の語の始まりへ（VS Code の cursorWordLeft）")
    XCTAssertTrue(opened.document.isDirty)
  }

  /// テンキーの Clear（`delete:`）は選択を消し（選択が無ければ何もしない）、⌃/（`insertRightToLeftSlash:`）は右から左の
  /// 印と `/` を入れる（NSTextView と同じ）。キーからセレクタへ写すのは入力の仕組みで、写すかは入力ソースに依るので
  /// （NSTextView も同じ）、入力の仕組みが送るのと同じ `doCommand(by:)` でセレクタを送る。
  func testClearAndControlSlashActLikeNSTextView() throws {
    let opened = try open("abc")
    _ = host(opened)
    let view = opened.surface.placed.view
    opened.surface.selectedRange = NSRange(location: 1, length: 0)
    view.doCommand(by: #selector(MetalTextView.delete(_:)))
    XCTAssertEqual(text(opened.document), "abc")
    opened.surface.selectedRange = NSRange(location: 1, length: 1)
    view.doCommand(by: #selector(MetalTextView.delete(_:)))
    XCTAssertEqual(text(opened.document), "ac")
    view.doCommand(by: #selector(MetalTextView.insertRightToLeftSlash(_:)))
    XCTAssertEqual(text(opened.document), "a\u{200F}/c")
    XCTAssertEqual(opened.surface.caretLocation, 3)
  }

  /// macOS の標準のキー割り当ての全セレクタに面が応える（応えなければ警告音）。入力ソースの切り替えと key view の移動は
  /// 入力システムと窓のもの。
  func testTheViewAnswersEveryStandardKeyBinding() throws {
    let url = URL(
      fileURLWithPath:
        "/System/Library/Frameworks/AppKit.framework/Resources/StandardKeyBinding.dict")
    let bindings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: Any])
    var selectors = Set<String>()
    func collect(_ value: Any) {
      if let selector = value as? String { selectors.insert(selector) }
      (value as? [Any])?.forEach(collect)
      (value as? [String: Any])?.values.forEach(collect)
    }
    bindings.values.forEach(collect)
    let elsewhere: Set = [
      "cycleToNextInputKeyboardLayout:", "cycleToNextInputScript:", "togglePlatformInputSystem:",
      "selectNextKeyView:", "selectPreviousKeyView:",
    ]
    XCTAssertGreaterThan(selectors.count, 50)
    let unanswered = selectors.subtracting(elsewhere).filter {
      !MetalTextView.instancesRespond(to: NSSelectorFromString($0))
    }
    XCTAssertEqual(unanswered, [])
  }

  /// ⌘Z は VS Code のまとめ方で戻る——語と直前の空白 1 つがまとまり、Enter の前で切れ、Enter の後に続けて打った字は同じ
  /// まとまり。⌘⇧Z で進み、戻した選択を置く。
  func testUndoGroupsLikeVSCode() throws {
    let opened = try open("")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    type(opened, "abc def")
    opened.surface.editor.perform(.newline(indents: true))
    type(opened, "gh")
    undo.undo()
    XCTAssertEqual(text(opened.document), "abc def")
    undo.undo()
    XCTAssertEqual(text(opened.document), "abc")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 3, length: 0))
    undo.undo()
    XCTAssertEqual(text(opened.document), "")
    XCTAssertFalse(undo.canUndo)
    undo.redo()
    undo.redo()
    XCTAssertEqual(text(opened.document), "abc def")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 7, length: 0))
    type(opened, "!")
    XCTAssertFalse(undo.canRedo, "新しい編集で redo は消える")
  }

  /// カーソルの移動と保存は undo の区切り。保存の後の編集を ⌘Z で戻せば未保存が解ける。
  func testMovesAndSavesBreakTheUndoGroup() throws {
    let opened = try open("")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    type(opened, "ab")
    opened.surface.editor.perform(.move(.left, extending: false))
    type(opened, "X")
    undo.undo()
    XCTAssertEqual(text(opened.document), "ab")
    type(opened, "Y")
    try opened.document.save()
    type(opened, "Z")
    undo.undo()
    XCTAssertEqual(text(opened.document), "aYb")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    XCTAssertFalse(opened.document.isDirty, "保存の後の編集を戻せば未保存が解ける")
  }

  /// 中身を変えない編集（大文字の語の大文字化・同じ字での上書き）は文書へ渡さない——版も未保存の印も進まず、undo も積まない。
  func testEditsThatChangeNothingLeaveNoTrace() throws {
    let opened = try open("ABC abc\n")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    let version = opened.document.version
    opened.surface.selectedRange = NSRange(location: 0, length: 3)
    opened.surface.editor.perform(.changeCase(.upper))
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 3), "変えた範囲を選ぶ")
    opened.surface.selectedRange = NSRange(location: 4, length: 1)
    type(opened, "a")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 5, length: 0))
    XCTAssertEqual(opened.document.version, version)
    XCTAssertFalse(opened.document.isDirty)
    XCTAssertFalse(undo.canUndo)
  }

  /// 外部変更の差し替えも undo に載り、前後で区切る。
  func testReplacingFromDiskIsUndoable() throws {
    let opened = try open("one\ntwo\n")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    opened.surface.selectedRange = NSRange(location: 3, length: 0)
    type(opened, "!")
    try Data("one\ntwo\nthree\n".utf8).write(to: opened.document.url)
    try opened.document.save(force: true)
    try Data("one\n2\nthree\n".utf8).write(to: opened.document.url)
    opened.document.reconcileWithDisk()
    XCTAssertEqual(text(opened.document), "one\n2\nthree\n")
    XCTAssertEqual(opened.surface.selectedRange.length, 0, "差し替えの後は選択が解ける")
    undo.undo()
    XCTAssertEqual(text(opened.document), "one!\ntwo\n", "差し替えだけが戻る")
    undo.undo()
    XCTAssertEqual(text(opened.document), "one\ntwo\n")
  }

  /// 印の立った文書を ⌘Z で保存時の本文まで戻すと、比べ終わった時点で外の版に差し替わる。差し替えは ⌘Z で戻せるが、
  /// redo は消える（redo の要素は差し替えた本文に当てられない）。
  func testUndoingToTheSavedTextTakesTheExternalChangeAndDropsRedo() throws {
    let opened = try open("one\n")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    opened.surface.selectedRange = NSRange(location: 3, length: 0)
    type(opened, "!")
    try Data("theirs\n".utf8).write(to: opened.document.url)
    opened.document.reconcileWithDisk()
    XCTAssertTrue(opened.document.isDiskChanged, "前提: 未保存なので印が立つ")

    undo.undo()
    XCTAssertEqual(text(opened.document), "one\n")
    XCTAssertTrue(undo.canRedo, "比べ終わるまでは redo が残る")
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    XCTAssertEqual(text(opened.document), "theirs\n", "未保存が解けた時点で外の版に差し替わる")
    XCTAssertFalse(opened.document.isDiskChanged)
    XCTAssertFalse(opened.document.isDirty)
    XCTAssertFalse(undo.canRedo, "redo は消える")

    undo.undo()
    XCTAssertEqual(text(opened.document), "one\n", "差し替えは ⌘Z で戻せる")
    XCTAssertTrue(opened.document.isDirty)
  }

  /// 遠くの行を編集した後にスクロールして戻り undo しても、本文は空にならず、その編集だけが戻る。
  func testUndoFarAwayRestoresOnlyThatEdit() throws {
    let original = (0..<3000).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let opened = try open(original)
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    let far = opened.document.text.lineStart(2500)
    opened.surface.selectedRange = NSRange(location: far, length: 0)
    type(opened, "far")
    opened.surface.scroll(toFirstLine: 0)
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    type(opened, "near")
    undo.undo()
    XCTAssertEqual(opened.surface.viewportLines.first, 0, accuracy: 1, "近くの undo は動かない")
    undo.undo()
    XCTAssertEqual(text(opened.document), original)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: far, length: 0))
    let (first, visible) = opened.surface.viewportLines
    XCTAssertTrue(first <= 2500 && 2500 < first + visible, "戻した場所が見える")
  }

  /// undo の要素が本文と一致しなければ（あってはならない）、本文に触れず、その面の undo を空にする。
  func testMismatchedUndoClearsTheHistoryWithoutTouchingTheText() throws {
    let opened = try open("abc\n")
    _ = host(opened)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    type(opened, "xyz")
    opened.document.surface(
      opened.surface,
      didChange: [TextEdit(range: NSRange(location: 0, length: 1), replacement: "Q")])
    opened.surface.rolesDidChange(IndexSet())
    undo.undo()
    XCTAssertEqual(text(opened.document), "Qyzabc\n")
    nextTurn()
    XCTAssertFalse(undo.canUndo)
  }

  /// 本文の通知と選択の通知は、この順で届く（配り先は新しい本文で選択を読む）。取引 1 回で材料の箱へは 1 回だけ書く——
  /// 新しい本文と新しいキャレットが同じ版に入る。
  func testATransactionWritesOnceAndNotifiesTextThenSelection() throws {
    let opened = try open("let a = 1\n", waitForColors: true)
    _ = host(opened)
    opened.document.baseline = "let a = 1\n"
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    var order: [String] = []
    opened.document.onTextChange = { _ in order.append("text") }
    opened.document.onSelectionChange = {
      order.append("selection \(opened.surface.caretLocation) \(opened.document.text.length)")
    }
    let before = opened.surface.drawn.revision
    type(opened, "x")
    XCTAssertEqual(order, ["text", "selection 1 11"])
    let material = opened.surface.drawn
    XCTAssertEqual(material.revision, before + 1, "写し・行の印・キャレットを 1 回で書く")
    XCTAssertEqual(material.content?.version, opened.document.version)
    XCTAssertEqual(material.caret.carets, [1])
  }

  /// 1 打鍵は 1 つの取引——セレクタが 2 つ届く ⌥↓（moveForward: と moveToEndOfParagraph:）でも材料の箱へは 1 回だけ
  /// 書き、途中の位置（1 字進んだだけのキャレット）のコマは出ない。打鍵の時刻は出来事の時刻を 1 つだけ添える。
  func testAKeystrokeIsOneTransaction() throws {
    let opened = try open("abc\ndef\n")
    _ = host(opened)
    opened.surface.flush()
    _ = opened.surface.material.take()
    let before = opened.surface.material.revision
    let down: TimeInterval = 100
    try key(
      opened, String(UnicodeScalar(NSDownArrowFunctionKey)!), [.option, .function], keyCode: 125,
      timestamp: down)
    XCTAssertEqual(opened.surface.caretLocation, 3)
    XCTAssertEqual(opened.surface.material.revision, before + 1)
    let typed: TimeInterval = 100.25
    try key(opened, "x", timestamp: typed)
    let material = opened.surface.material.take()
    XCTAssertEqual(material.keystrokes, [down, typed], "打鍵ごとに出来事の時刻（移動の打鍵も打鍵→画面の遅れに数える）")
    XCTAssertEqual(text(opened.document), "abcx\ndef\n")
  }

  /// 編集の後に移動が続く打鍵（⌃O は insertNewlineIgnoringFieldEditor: と moveBackward:）も 1 つの取引——後のセレクタは
  /// 同じ打鍵で変わった本文の上で動き、材料の箱へは 1 回だけ書く（改行だけ入ってキャレットが次の行にあるコマは出ない）。
  func testAKeystrokeThatEditsThenMovesIsOneTransaction() throws {
    let opened = try open("abc\n")
    _ = host(opened)
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    let before = opened.surface.drawn.revision
    try key(opened, "o", .control, keyCode: 31)
    XCTAssertEqual(text(opened.document), "ab\nc\n")
    XCTAssertEqual(opened.surface.caretLocation, 2, "改行の前に残る")
    XCTAssertEqual(opened.surface.material.revision, before + 1)
    XCTAssertEqual(opened.surface.drawn.caret.carets, [2])
  }

  /// 出す 1 か所は材料の版を先に決め、見せ方の位置をその版に結んでから材料を書く——材料を書く時点で位置は置いてあり、
  /// 描画スレッドは新しい材料を読むまで前の位置を描く（新しい本文を古い位置で描くコマを出さない）。位置と対になる版は、
  /// 置き場の材料の版。
  func testTheScrollIsPlacedBeforeTheMaterialIsWritten() throws {
    let opened = try open((0..<500).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 400, height: 200))
    let scroll = opened.surface.placed.scroll
    let box = opened.surface.placed.box
    let revision = box.revision
    let seen = OSAllocatedUnfairLock<(placed: Double, shown: Double)?>(initialState: nil)
    opened.surface.transact {
      opened.surface.editor.perform(.move(.documentEnd, extending: false))
      opened.surface.write { _ in
        let placed = scroll.peek(at: 0).position.y
        let shown = scroll.frame(at: 0, material: revision).position.y
        seen.withLock { $0 = (placed, shown) }
      }
    }
    XCTAssertNil(seen.withLock { $0 }, "取引の確定では箱へ書かない")
    opened.surface.flush()
    let (placed, shown) = try XCTUnwrap(seen.withLock { $0 })
    XCTAssertGreaterThan(placed, 0, "材料を書く前に、見せ方の位置は置いてある")
    XCTAssertEqual(shown, 0, "古い材料のコマは前の位置")
    XCTAssertEqual(box.revision, revision + 1)
    XCTAssertEqual(
      scroll.frame(at: 0, material: revision + 1).position.y, placed)
  }

  /// 打鍵の後の横の「見えるところまで」は、行を組む描画スレッドが解く——main は論理の位置だけを材料に添え、描画スレッドが
  /// キャレットの行を組んで横へ寄せる。
  func testTypingRevealsTheCaretHorizontallyOnTheRenderThread() throws {
    let opened = try open(String(repeating: "x", count: 300) + "\n", wraps: false)
    _ = host(opened, size: CGSize(width: 400, height: 120))
    opened.surface.selectedRange = NSRange(location: 300, length: 0)
    type(opened, "y")
    XCTAssertEqual(opened.surface.hiddenColumns, 0, "main は横に寄せない")
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.hiddenColumns > 0 }, "描画スレッドが行の末尾まで寄せる")
    let surface = opened.surface
    XCTAssertGreaterThanOrEqual(surface.hiddenColumns + surface.visibleColumns + 0.5, 301)
  }

  /// 描画スレッドは頼まれた横の「見えるところまで」を 1 度だけ解く——寄せた後に人が横へ戻せば、次のコマも戻したまま
  /// （同じ頼みで寄せ直さない）。次の打鍵はまた寄せる。
  func testTheHorizontalRevealIsSolvedOnce() throws {
    let opened = try open(String(repeating: "x", count: 300) + "\n", wraps: false)
    _ = host(opened, size: CGSize(width: 400, height: 120))
    opened.surface.selectedRange = NSRange(location: 300, length: 0)
    type(opened, "y")
    _ = opened.surface.snapshot()
    pumpMain(until: { opened.surface.hiddenColumns > 0 }, "前提: 行の末尾まで寄せる")
    opened.surface.placed.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(100_000, 0), precise: true))
    XCTAssertEqual(opened.surface.hiddenColumns, 0, "前提: 人が行頭へ戻した")
    _ = opened.surface.snapshot()
    _ = opened.surface.snapshot()
    XCTAssertEqual(opened.surface.hiddenColumns, 0, "戻したまま")
    type(opened, "z")
    _ = opened.surface.snapshot()
    // 「戻したまま」の対。同じ時点で、起きる場合を待たずに確かめる。
    XCTAssertGreaterThan(opened.surface.hiddenColumns, 0, "次の打鍵はまた寄せる")
  }
}
