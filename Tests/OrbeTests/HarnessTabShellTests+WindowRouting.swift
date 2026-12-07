import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブのキー配送（単一降下・IME 変換中保護・`harnessRouting` 3 択・overlay ガード）と
/// 実窓での単独連エディター・`browserPeekUnderlay`・右シート焦点復帰を守る。
extension HarnessTabShellTests {
  private func makeHarnessWindow(
    dir: String,
    tabs: [TabState]
  ) throws -> (WindowController, OrbeWindowFake) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: tabs)])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    return (wc, window)
  }

  /// 正常配線された `HarnessTabHostView` は IME 変換中保護・3 択（window / block / passthrough）・overlay ガードを行う。
  func testHarnessTabHostViewKeyRoutingIMEProtectionAndOverlayGuard() {
    var overlayOpen = false
    var commands: [WindowCommand] = []
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    host.isHostOverlayPresented = { overlayOpen }
    host.onWindowCommand = { commands.append($0) }

    let editor = NSTextView(frame: host.bounds)
    host.setContent(editor)
    host.focusTarget = { editor }

    let window = OrbeWindowFake(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    _ = holdUntilTestEnds(window)
    defer { window.contentView = nil }

    host.focus(in: window)
    XCTAssertTrue(host.ownsKeyRouting)

    // 1. IME 変換中は window / block を含め素通しする。
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(host.performKeyEquivalent(with: .key("b")), "変換中は ⌘B を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("t")), "変換中は ⌘T を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("f")), "変換中は ⌘F を素通し")
    XCTAssertTrue(commands.isEmpty)
    editor.unmarkText()

    // 2. 非変換中: passthrough（⌘↑ / ⌘↓）は素通し、block は消費無動作、window は転送。
    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    XCTAssertFalse(host.performKeyEquivalent(with: .key(up)), "⌘↑ は素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key(down)), "⌘↓ は素通し")
    for event in [
      NSEvent.key("f"), NSEvent.key("s"), NSEvent.key("="), NSEvent.key("l"),
      NSEvent.key("i", [.command, .option]),
    ] {
      XCTAssertTrue(host.performKeyEquivalent(with: event), "block キーは消費する")
    }
    XCTAssertTrue(commands.isEmpty)

    XCTAssertTrue(host.performKeyEquivalent(with: .key("e")))
    XCTAssertTrue(host.performKeyEquivalent(with: .key("r")))
    XCTAssertTrue(host.performKeyEquivalent(with: .key("b")))
    XCTAssertEqual(commands, [.toggleEditorFace, .renameTab, .toggleBrowser])

    // 3. overlay 表示中・非表示中・非焦点中は横取りしない。
    overlayOpen = true
    XCTAssertFalse(host.ownsKeyRouting)
    XCTAssertFalse(host.performKeyEquivalent(with: .key("e")))
    overlayOpen = false
    host.isHidden = true
    XCTAssertFalse(host.ownsKeyRouting)
    host.isHidden = false
    window.makeFirstResponder(nil)
    XCTAssertFalse(host.ownsKeyRouting)
  }

  /// [バグ疑い・致命] 実窓 `WindowController` で前面ハーネス焦点時に `ownsKeyRouting` が成立し、
  /// 単一降下ゲート・IME 変換中保護・`⌘E` / `.block` 裁定が機能すべき。
  func testWindowKeyRoutingSingleDescentIMEProtectionAndOverlayGuard() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeHarnessWindow(
      dir: dir, tabs: [.harness(cwd: dir, conversationId: UUID())])
    defer { wc.finalizeHarnessForTermination() }

    let tab = try XCTUnwrap(wc.activeTab)
    let host = try XCTUnwrap(tab.harnessBody?.hostView)
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    host.setContent(editor)
    host.focusTarget = { editor }
    host.focus(in: window)

    let reason =
      "WindowController.swift:294 の self?.model.overlay != .none が Optional.none と推論され、"
      + "isHostOverlayPresented() が常に true となり ownsKeyRouting が全滅する"
    XCTExpectFailure(reason) {
      XCTAssertTrue(host.ownsKeyRouting, "overlay なし＋焦点ありなら ownsKeyRouting == true")
      editor.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertFalse(window.performKeyEquivalent(with: .key("b")), "変換中は ⌘B を横取りしない")
      XCTAssertEqual(wc.browserMode, .closed)
      editor.unmarkText()

      XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F は block 消費する")
      XCTAssertTrue(window.performKeyEquivalent(with: .key("e")), "⌘E でエディターが開く")
      XCTAssertTrue(tab.group.view.isEditorOpen)
    }
  }

  /// ハーネス単独連が content に載ってエディター開閉でき、全面ブラウザの Peek 直下表示が `.harness`、
  /// 右シート焦点中のプレースホルダクリックでハーネス面へ焦点復帰する。
  func testHarnessAloneGroupEditorBrowserPeekUnderlayAndSheetFocusReturn() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeHarnessWindow(
      dir: dir, tabs: [.harness(cwd: dir, conversationId: UUID())])
    defer { wc.finalizeHarnessForTermination() }

    let tab = try XCTUnwrap(wc.activeTab)
    let host = try XCTUnwrap(tab.harnessBody?.hostView)
    XCTAssertTrue(tab.group.view.superview === wc.model.content, "ハーネス単独連が content に載る")
    XCTAssertEqual(wc.browserPeekUnderlay, .harness)

    wc.toggleEditorFace()
    XCTAssertTrue(tab.group.view.isEditorOpen)
    XCTAssertEqual(wc.browserPeekUnderlay, .editor)
    wc.toggleEditorFace()
    XCTAssertFalse(tab.group.view.isEditorOpen)
    XCTAssertEqual(wc.browserPeekUnderlay, .harness)

    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: true)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    let hit = host.hitTest(NSPoint(x: host.frame.midX, y: host.frame.midY))
    XCTAssertTrue(hit === host)
    hit?.mouseDown(with: host.mouseEvent(.leftMouseDown, at: NSPoint(x: 10, y: 10)))
    XCTAssertTrue(window.firstResponder === host, "クリックでハーネスへ焦点が戻る")
  }
}
