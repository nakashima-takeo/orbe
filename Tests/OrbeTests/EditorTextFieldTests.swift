import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class EditorTextFieldTests: OrbeTestCase {
  @Observable final class Probe {
    var text = ""
    var focused = false
    var wantsFocus = false
    var applied = 0
  }

  private struct Content: View {
    static let frameHeight: CGFloat = 26
    static let accessoryWidth: CGFloat = 30
    let probe: Probe

    var body: some View {
      EditorFieldFrame(height: Self.frameHeight, isFocused: probe.focused) {
        EditorTextField(
          text: probe.text, placeholder: "", font: .systemFont(ofSize: 12), placeholderColor: .gray,
          wantsFocus: probe.wantsFocus,
          requestDidApply: {
            probe.wantsFocus = false
            probe.applied += 1
          },
          onTextChange: { probe.text = $0 }, onFocusChange: { probe.focused = $0 })
      } accessory: {
        Text("3/5").frame(width: Self.accessoryWidth)
      }
    }
  }

  private final class Holder: NSView {
    var lets = true
    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool { lets }
  }

  private final class Background: NSView {
    weak var holder: Holder?
    override func mouseDown(with event: NSEvent) {
      if let holder { window?.makeFirstResponder(holder) }
    }
  }

  private struct Hosted {
    let window: NSWindow
    let host: NSHostingView<Content>
    let holder: Holder

    @MainActor var fieldHasFocus: Bool {
      (window.firstResponder as? NSView)?.isDescendant(of: host) == true
    }
  }

  private func hosted(_ probe: Probe) -> Hosted {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless],
      backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    let root = Background(frame: window.contentLayoutRect)
    window.contentView = root
    let holder = Holder(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
    root.holder = holder
    root.addSubview(holder)
    let host = NSHostingView(rootView: Content(probe: probe))
    host.frame = NSRect(x: 0, y: 30, width: 300, height: 30)
    root.addSubview(host)
    window.makeFirstResponder(holder)
    addTeardownBlock { @MainActor in window.contentView = nil }
    return Hosted(window: window, host: host, holder: holder)
  }

  private func runScheduledWork() {
    final class Mark: @unchecked Sendable { var reached = false }
    let mark = Mark()
    RunLoop.main.perform { mark.reached = true }
    pumpMain(until: { mark.reached }, "ランループの目印")
  }

  func testARequestMadeWhileTheFieldIsOutOfTheWindowIsAppliedWhenItArrives() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    hosted.host.layoutSubtreeIfNeeded()
    hosted.host.removeFromSuperview()
    probe.wantsFocus = true
    hosted.host.layoutSubtreeIfNeeded()
    runScheduledWork()
    XCTAssertEqual(probe.applied, 0, "前提: 窓に無い間は当てない")

    hosted.window.contentView?.addSubview(hosted.host)
    runScheduledWork()
    XCTAssertTrue(
      hosted.fieldHasFocus,
      "欄が窓に載った時点で焦点が入る（目印を待つだけで焦点が入る。焦点が入らなくなれば、"
        + "testADeclinedRequestIsDroppedAndDoesNotTakeTheFocusLater が「焦点を奪わない」を確かめる時点は、効果が届く前になる）")
    XCTAssertEqual(probe.applied, 1, "要求は消える")
  }

  func testADeclinedRequestIsDroppedAndDoesNotTakeTheFocusLater() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    hosted.host.layoutSubtreeIfNeeded()
    hosted.holder.lets = false
    probe.wantsFocus = true
    pumpMain(until: { probe.applied == 1 }, "要求は当たって消える")
    XCTAssertTrue(hosted.window.firstResponder === hosted.holder, "断られれば焦点は元の所")

    hosted.holder.lets = true
    hosted.host.removeFromSuperview()
    hosted.window.contentView?.addSubview(hosted.host)
    runScheduledWork()
    XCTAssertTrue(hosted.window.firstResponder === hosted.holder, "後で焦点を奪わない")
  }

  private func focusField(_ hosted: Hosted, _ probe: Probe) throws -> NSTextView {
    probe.wantsFocus = true
    pumpMain(until: { hosted.fieldHasFocus }, "欄に焦点")
    return try XCTUnwrap(hosted.window.firstResponder as? NSTextView)
  }

  func testUndoAndRedoReachTheCallersValue() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    hosted.host.layoutSubtreeIfNeeded()
    let editor = try focusField(hosted, probe)
    editor.insertText("ab", replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(probe.text, "ab", "前提: 打った字が届く")
    let undo = try XCTUnwrap(editor.undoManager)
    pumpMainOnce()

    undo.undo()
    XCTAssertEqual(editor.string, "", "前提: 欄の字が戻る")
    XCTAssertEqual(probe.text, "", "取り消しで使う側の値も戻る")
    undo.redo()
    XCTAssertEqual(probe.text, "ab", "やり直しで使う側の値も進む")
  }

  func testReplacingTheTextFromOutsideDiscardsTheUndoHistory() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    hosted.host.layoutSubtreeIfNeeded()
    let editor = try focusField(hosted, probe)
    editor.insertText("alpha beta", replacementRange: NSRange(location: 0, length: 0))
    pumpMainOnce()
    XCTAssertTrue(editor.undoManager?.canUndo == true, "前提: 打鍵を取り消せる")
    hosted.window.makeFirstResponder(hosted.holder)

    probe.text = "x"
    hosted.host.layoutSubtreeIfNeeded()
    let back = try focusField(hosted, probe)

    XCTAssertEqual(back.string, "x", "前提: 差し替えた中身")
    XCTAssertFalse(back.undoManager?.canUndo == true, "差し替える前の履歴は残らない")
  }

  private func pointsOutsideTheInput(_ hosted: Hosted) throws -> [(String, NSPoint)] {
    func input(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField, field.isEditable { return field }
      return view.subviews.lazy.compactMap(input(in:)).first
    }
    hosted.host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(input(in: hosted.host))
    let rect = hosted.host.convert(field.bounds, from: field)
    let frame = NSRect(
      x: 0, y: (hosted.host.bounds.height - Content.frameHeight) / 2,
      width: hosted.host.bounds.width, height: Content.frameHeight)
    XCTAssertGreaterThan(rect.minY - frame.minY, 2, "前提: 入力欄の上に余白がある")
    let edge: CGFloat = 0.75
    let corner: CGFloat = 3
    return [
      ("上の縁", NSPoint(x: rect.midX, y: frame.minY + edge)),
      ("下の縁", NSPoint(x: rect.midX, y: frame.maxY - edge)),
      ("左の縁", NSPoint(x: frame.minX + edge, y: frame.midY)),
      ("右の縁", NSPoint(x: frame.maxX - edge, y: frame.midY)),
      ("左上の角", NSPoint(x: frame.minX + corner, y: frame.minY + corner)),
      (
        "虫眼鏡",
        NSPoint(
          x: rect.minX - Theme.Layout.editorFieldGap - Theme.Layout.editorFieldGlyph / 2,
          y: rect.midY)
      ),
      ("上の余白", NSPoint(x: rect.midX, y: frame.minY + 2)),
      (
        "添え物の文",
        NSPoint(
          x: frame.maxX - Theme.Layout.editorFieldPadTrailing - Content.accessoryWidth / 2,
          y: frame.midY)
      ),
    ]
  }

  func testPressingTheFrameOutsideTheInputFocusesTheField() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    placeOffscreen(hosted.window)
    let points = try pointsOutsideTheInput(hosted)
    let above = NSPoint(
      x: points[0].1.x, y: (hosted.host.bounds.height - Content.frameHeight) / 2 - 1)
    try click(hosted.host, at: above)
    flush(hosted.window)
    XCTAssertFalse(hosted.fieldHasFocus, "前提: 枠の外（上の縁の 1 つ外）を押しても焦点は入らない")
    for (label, point) in points {
      hosted.window.makeFirstResponder(hosted.holder)
      flush(hosted.window)

      try click(hosted.host, at: point)
      flush(hosted.window)

      XCTAssertTrue(hosted.fieldHasFocus, "\(label)を押すと欄に焦点が入る")
    }
  }

  func testPressingTheFrameWhileTheFieldHasTheFocusKeepsTheCaret() throws {
    let probe = Probe()
    let hosted = hosted(probe)
    placeOffscreen(hosted.window)
    let points = try pointsOutsideTheInput(hosted)
    let editor = try focusField(hosted, probe)
    editor.insertText("abcdef", replacementRange: NSRange(location: 0, length: 0))
    flush(hosted.window)
    XCTAssertTrue(probe.focused, "前提: 枠線が描かれている")
    for (label, point) in points {
      editor.setSelectedRange(NSRange(location: 2, length: 0))

      try click(hosted.host, at: point)
      flush(hosted.window)

      XCTAssertTrue(hosted.window.firstResponder === editor, "\(label): 焦点は欄のまま")
      XCTAssertEqual(
        editor.selectedRange(), NSRange(location: 2, length: 0), "\(label): キャレットは動かない")
    }
  }
}
