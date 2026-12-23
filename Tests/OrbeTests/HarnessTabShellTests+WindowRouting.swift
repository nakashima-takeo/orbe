import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブのキー配送（単一降下・IME 変換中保護・`ChromeAction.scope` による振り分け・overlay ガード）と
/// 実窓での単独連エディター・1 クリック焦点復帰を守る。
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
    return (wc, window)
  }

  private func mountEditor(in host: HarnessTabHostView) -> (OrbeWindowFake, NSTextView) {
    let editor = NSTextView(frame: host.bounds)
    host.setContent(editor)
    host.focusTarget = { editor }
    let window = OrbeWindowFake(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    _ = holdUntilTestEnds(window)
    host.focus(in: window)
    return (window, editor)
  }

  /// 正常配線された `HarnessTabHostView` は IME 変換中保護・window コマンドの転送・面ローカル操作の振り分け・overlay ガードを行う。
  func testHarnessTabHostViewKeyRoutingIMEProtectionAndOverlayGuard() {
    var overlayOpen = false
    var commands: [WindowCommand] = []
    var faceActions: [HarnessFaceChromeAction] = []
    var showsStream = false
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    host.isHostOverlayPresented = { overlayOpen }
    host.onWindowCommand = { commands.append($0) }
    host.onHarnessFaceAction = { action in
      if showsStream { faceActions.append(action) }
      return showsStream
    }

    let (window, editor) = mountEditor(in: host)
    defer { window.contentView = nil }
    XCTAssertTrue(host.ownsKeyRouting)

    // 1. IME 変換中は window コマンドも面ローカル操作も素通しする。
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(host.performKeyEquivalent(with: .key("e")), "変換中は ⌘E を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("t")), "変換中は ⌘T を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("f")), "変換中は ⌘F を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("b")), "変換中は ⌘B を素通し")
    XCTAssertTrue(commands.isEmpty)
    editor.unmarkText()

    // 2. 非変換中: ⌘↑ / ⌘↓ は会話ストリームの表示中だけ処理し、それ以外は素通しする。
    XCTAssertFalse(host.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertFalse(host.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    showsStream = true
    XCTAssertTrue(host.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertTrue(host.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    XCTAssertEqual(faceActions, [.scrollToTop, .scrollToBottom])
    // ハーネスで働かない面ローカル操作は無動作で消費し、window コマンドは転送する。
    for event in [
      NSEvent.key("f"), NSEvent.key("s"), NSEvent.key("b"),
    ] {
      XCTAssertTrue(host.performKeyEquivalent(with: event), "ハーネスで働かないキーは消費する")
    }
    XCTAssertTrue(commands.isEmpty)

    XCTAssertTrue(host.performKeyEquivalent(with: .key("e")))
    XCTAssertTrue(host.performKeyEquivalent(with: .key("r")))
    XCTAssertEqual(commands, [.toggleEditorFace, .renameTab])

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

  /// 文字サイズのキーは面へ渡し、面が受けない状態でも消費する。IME 変換中は渡さずに素通しする。
  func testTextZoomKeysReachTheFaceAndAreConsumedEvenWhenDeclined() {
    let host = HarnessTabHostView()
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    var received: [HarnessFaceChromeAction] = []
    var accepts = true
    host.onHarnessFaceAction = { action in
      received.append(action)
      return accepts
    }
    let (window, editor) = mountEditor(in: host)
    defer { window.contentView = nil }

    for isAccepted in [true, false] {
      accepts = isAccepted
      received = []
      for key in ["+", "=", "-", "0"] {
        XCTAssertTrue(host.performKeyEquivalent(with: .key(key)), "\(key) \(isAccepted)")
      }
      XCTAssertEqual(
        received,
        [
          .adjustTextZoom(.increase), .adjustTextZoom(.increase), .adjustTextZoom(.decrease),
          .adjustTextZoom(.reset),
        ])
    }

    received = []
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(host.performKeyEquivalent(with: .key("=")))
    XCTAssertEqual(received, [])
  }

  /// 実窓 `WindowController` で前面ハーネス焦点時に `ownsKeyRouting` が成立し、
  /// overlay ガード・単一降下ゲート（変換中抑止と非変換時肯定の対）・`⌘E` と無動作消費の裁定、
  /// およびエディター面表示中の非奪取が機能する。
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

    // IME 変換中は availableWithoutTabs（⌘,・⌘E）も単一降下ゲートで横取りしない。
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(window.performKeyEquivalent(with: .key(",")), "変換中は ⌘, を横取りしない")
    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertFalse(window.performKeyEquivalent(with: .key("e")), "変換中は ⌘E を横取りしない")
    XCTAssertFalse(tab.group.view.isEditorOpen)
    editor.unmarkText()

    // 対の確認: 非変換時の availableWithoutTabs（⌘,）は単一降下で設定パレットを開く。
    XCTAssertTrue(window.performKeyEquivalent(with: .key(",")), "非変換時は ⌘, で設定パレットが開く")
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    wc.dismissPalette()
    nextTurn()
    host.focus(in: window)

    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F は無動作で消費する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")), "⌘B は無動作で消費する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("e")), "⌘E でエディターが開く")
    XCTAssertTrue(tab.group.view.isEditorOpen)
    XCTAssertFalse(wc.activeHarnessOwnsKeyRouting, "エディター面表示中はハーネスがキー所有権を手放す")
  }

  /// ハーネス単独連が content に載ってエディター開閉でき、非焦点状態のハーネス面クリックで
  /// `OrbeWindow.sendEvent` 経由の 1 クリック焦点復帰が成立する。
  func testHarnessAloneGroupEditorAndClickFocusReturn() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeHarnessWindow(
      dir: dir, tabs: [.harness(cwd: dir, conversationId: UUID())], offscreenClickCapable: true)
    defer { wc.finalizeHarnessForTermination() }
    placeOffscreen(window)
    _ = holdUntilTestEnds(window)

    let tab = try XCTUnwrap(wc.activeTab)
    let host = try XCTUnwrap(tab.harnessBody?.hostView)
    XCTAssertTrue(tab.group.view.superview === wc.model.content, "ハーネス単独連が content に載る")

    wc.toggleEditorFace()
    XCTAssertTrue(tab.group.view.isEditorOpen)
    wc.toggleEditorFace()
    XCTAssertFalse(tab.group.view.isEditorOpen)

    window.makeFirstResponder(nil)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertFalse(host.focusIsInside, "前提: ハーネス面は非焦点状態")
    let clickPoint = host.convert(NSPoint(x: 40, y: host.bounds.midY), to: nil)
    let hit = window.contentView?.hitTest(clickPoint)
    XCTAssertTrue(hit === host || hit?.isDescendant(of: host) == true, "露出ハーネス面へ命中する")
    deliverClick(at: clickPoint, in: window)
    XCTAssertTrue(host.focusIsInside, "クリックでハーネスへ焦点が戻る")
  }
}
