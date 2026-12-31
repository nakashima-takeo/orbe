import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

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
    return (wc, window)
  }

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

    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(host.performKeyEquivalent(with: .key("e")), "変換中は ⌘E を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("t")), "変換中は ⌘T を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("f")), "変換中は ⌘F を素通し")
    XCTAssertFalse(host.performKeyEquivalent(with: .key("b")), "変換中は ⌘B を素通し")
    XCTAssertTrue(commands.isEmpty)
    editor.unmarkText()

    XCTAssertFalse(host.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertFalse(host.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    for key in ["+", "=", "-", "0"] {
      XCTAssertTrue(host.performKeyEquivalent(with: .key(key)), "⌘\(key) は面が受けなくても消費する")
    }
    showsStream = true
    XCTAssertTrue(host.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    XCTAssertTrue(host.performKeyEquivalent(with: .specialKey(.downArrow, .command)))
    XCTAssertEqual(faceActions, [.scrollToTop, .scrollToBottom])
    for event in [NSEvent.key("s"), NSEvent.key("b")] {
      XCTAssertTrue(host.performKeyEquivalent(with: event), "ハーネスで働かないキーは消費する")
    }
    XCTAssertTrue(commands.isEmpty)

    XCTAssertTrue(host.performKeyEquivalent(with: .key("e")))
    XCTAssertTrue(host.performKeyEquivalent(with: .key("r")))
    XCTAssertEqual(commands, [.toggleEditorFace, .renameTab])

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

  func testWindowKeyRoutingSingleDescentIMEProtectionAndOverlayGuard() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeHarnessWindow(
      dir: dir, tabs: [.harness(cwd: dir, conversationId: UUID())])
    defer { wc.session.finalizeHarnessForTermination() }

    let tab = try XCTUnwrap(wc.activeTab)
    let host = try XCTUnwrap(wc.harnessHost(of: tab))
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    host.setContent(editor)
    host.focusTarget = { editor }
    host.focus(in: window)
    XCTAssertTrue(host.focusIsInside)
    XCTAssertTrue(host.ownsKeyRouting, "overlay なし＋焦点ありなら ownsKeyRouting == true")

    wc.showHelp()
    XCTAssertTrue(host.focusIsInside, "前提: 焦点が背後ハーネスに残っている")
    XCTAssertFalse(host.ownsKeyRouting, "overlay 表示中は ownsKeyRouting == false")
    XCTAssertFalse(window.performKeyEquivalent(with: .key("e")), "overlay 表示中は ⌘E を横取りしない")
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen)
    wc.dismissHelp()
    XCTAssertTrue(host.ownsKeyRouting, "overlay 閉鎖後に ownsKeyRouting が復帰する")

    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(window.performKeyEquivalent(with: .key(",")), "変換中は ⌘, を横取りしない")
    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertFalse(window.performKeyEquivalent(with: .key("e")), "変換中は ⌘E を横取りしない")
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen)
    editor.unmarkText()

    XCTAssertTrue(window.performKeyEquivalent(with: .key(",")), "非変換時は ⌘, で設定パレットが開く")
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    wc.dismissPalette()
    nextTurn()
    host.focus(in: window)

    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F はドラフトでも消費する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")), "⌘B は無動作で消費する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("e")), "⌘E でエディターが開く")
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertFalse(wc.activeHarnessOwnsKeyRouting, "エディター面表示中はハーネスがキー所有権を手放す")
  }
}
