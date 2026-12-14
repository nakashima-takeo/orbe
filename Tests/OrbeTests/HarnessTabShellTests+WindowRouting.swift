import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブのキー配送（単一降下・IME 変換中保護・`harnessRouting` 3 択・overlay ガード）と
/// 実窓での単独連エディター・`browserPeekUnderlay`・右シート焦点復帰を守る。
extension HarnessTabShellTests {
  private func makeHarnessWindow(
    dir: String,
    tabs: [TabState],
    offscreenClickCapable: Bool = false
  ) throws -> (WindowController, OrbeWindowFake) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: tabs)])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window: OrbeWindowFake =
      offscreenClickCapable
      ? OffscreenOrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
        styleMask: [.borderless], backing: .buffered, defer: false)
      : OrbeWindowFake()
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

  /// 実窓 `WindowController` で前面ハーネス焦点時に `ownsKeyRouting` が成立し、
  /// overlay ガード・単一降下ゲート（変換中抑止と非変換時肯定の対）・`⌘E` / `.block` 裁定、
  /// および全面ブラウザ表示中の非奪取が機能する。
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
    XCTAssertTrue(host.focusIsInside)
    XCTAssertTrue(host.ownsKeyRouting, "overlay なし＋焦点ありなら ownsKeyRouting == true")

    // 実窓 overlay 表示中は背後ハーネスがキーを横取りしない（逆向き誤配線を防ぐ）。
    wc.showHelp()
    XCTAssertTrue(host.focusIsInside, "前提: 焦点が背後ハーネスに残っている")
    XCTAssertFalse(host.ownsKeyRouting, "overlay 表示中は ownsKeyRouting == false")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("e")), "overlay 表示中は ⌘E を横取りしない")
    XCTAssertFalse(tab.group.view.isEditorOpen)
    wc.dismissHelp()
    XCTAssertTrue(host.ownsKeyRouting, "overlay 閉鎖後に ownsKeyRouting が復帰する")

    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(window.performKeyEquivalent(with: .key("b")), "変換中は ⌘B を横取りしない")
    XCTAssertEqual(wc.browserMode, .closed)

    // 対照: 右シート表示中は背後ハーネス焦点の所有権を維持し、変換中 ⌘B も素通しする。
    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: false)
    XCTAssertTrue(host.ownsKeyRouting, "右シート表示中は ownsKeyRouting == true を維持")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("b")), "右シート変換中は ⌘B を素通し")
    XCTAssertEqual(wc.browserMode, .sheet)

    // 全面ブラウザ表示中は焦点・変換が残っていても所有権を手放し、タブ不要 ⌘B は window 経路で閉じる。
    wc.setBrowserMode(.full, animated: false, focusingBrowser: false)
    XCTAssertTrue(host.focusIsInside, "前提: 焦点が背後ハーネスに残っている")
    XCTAssertTrue(editor.hasMarkedText(), "前提: 変換状態が背後ハーネスに残っている")
    XCTAssertFalse(host.ownsKeyRouting, "全面ブラウザ表示中は ownsKeyRouting == false")
    editor.unmarkText()
    XCTAssertFalse(window.performKeyEquivalent(with: .key("w")), "全面ブラウザ中は背後 ⌘W を奪わない")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("r")), "全面ブラウザ中は背後 ⌘R を奪わない")
    XCTAssertFalse(
      window.performKeyEquivalent(with: .key("F", [.command, .shift])),
      "全面ブラウザ中は背後 ⌘⇧F を奪わない")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("f")), "全面ブラウザ中は背後 .block ⌘F を奪わない")
    XCTAssertEqual(wc.current.tabs.count, 1)
    XCTAssertNil(wc.statusModel.editingIndex)
    XCTAssertFalse(tab.group.view.isEditorOpen)
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")), "全面ブラウザ時は window 経路で ⌘B を処理")
    XCTAssertEqual(wc.browserMode, .closed, "全面ブラウザが閉じる")
    editor.unmarkText()

    // 対の確認: 非変換時の availableWithoutTabs（⌘B）は単一降下で右シートを開く。
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")), "非変換時は ⌘B でブラウザが開く")
    XCTAssertEqual(wc.browserMode, .sheet)
    wc.setBrowserMode(.closed, animated: false)
    host.focus(in: window)

    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F は block 消費する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("e")), "⌘E でエディターが開く")
    XCTAssertTrue(tab.group.view.isEditorOpen)
  }

  /// ハーネス単独連が content に載ってエディター開閉でき、全面ブラウザの Peek 直下表示が `.harness`、
  /// 右シート焦点中のハーネス面クリックで `OrbeWindow.sendEvent` 経由の 1 クリック焦点復帰が成立する。
  func testHarnessAloneGroupEditorBrowserPeekUnderlayAndSheetFocusReturn() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeHarnessWindow(
      dir: dir, tabs: [.harness(cwd: dir, conversationId: UUID())], offscreenClickCapable: true)
    defer { wc.finalizeHarnessForTermination() }
    placeOffscreen(window)
    _ = holdUntilTestEnds(window)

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
    XCTAssertFalse(host.focusIsInside, "前提: 右シートブラウザに焦点がある")
    let clickPoint = host.convert(NSPoint(x: 40, y: host.bounds.midY), to: nil)
    let hit = window.contentView?.hitTest(clickPoint)
    XCTAssertTrue(hit === host || hit?.isDescendant(of: host) == true, "左側の露出ハーネス面へ命中する")
    deliverClick(at: clickPoint, in: window)
    XCTAssertTrue(host.focusIsInside, "クリックでハーネスへ焦点が戻る")
    XCTAssertFalse(wc.browserWasFocused, "焦点復帰に伴いブラウザ焦点記憶が解除される")
  }
}
