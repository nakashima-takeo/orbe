import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerFocusRestoreTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  func testWindowCommandRoutesSurfaceToWindowController() {
    let wc = WindowController()
    let surface = wc.window.firstResponder as! SurfaceView
    wc.session.newTab()
    let second = wc.window.firstResponder as! SurfaceView
    XCTAssertFalse(second === surface, "前提: 新タブの surface へフォーカスが移っている")

    second.perform(.prevTab)
    XCTAssertTrue(wc.window.firstResponder === surface, "prevTab が届けば元タブの surface へ戻る")

    surface.perform(.nextTab)
    XCTAssertFalse(wc.window.firstResponder === surface, "nextTab が届けば隣タブの surface へ移る")
  }

  @MainActor
  func testOverlayBlocksKeyViewLoopEntryIntoContentAndRestoresAfterDismiss() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("keyloop-doc", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let docURL = try caseFile("keyloop-doc/note.txt", "body")
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.autorecalculatesKeyViewLoop = true
    let wc = WindowController(window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    _ = try wc.faces(of: tab.group).editor.open(docURL, as: .pinned)
    wc.toggleEditorFace()
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertNil(window.keyViewBlockedSubtree?(), "オーバーレイ非表示時は進入禁止を掛けない")

    wc.showWorkspaceCreate(name: nil)
    flush(window)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.string == "~" },
      "前面オーバーレイのパス欄へ焦点が当たる")
    nextTurn()
    XCTAssertTrue(
      window.keyViewBlockedSubtree?() === wc.model.content,
      "前面オーバーレイ中は背面 content 配下へのキービュー進入を禁止する")

    let createModel = try XCTUnwrap(wc.model.workspaceCreate)
    let tabEvent = keyEvent("\t", keyCode: 48, in: window)
    let backtabEvent = keyEvent("\u{19}", keyCode: 48, flags: [.shift], in: window)
    deliverKeyDown(tabEvent, to: window)
    flush(window)
    let nameEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertEqual(nameEditor.string, createModel.curName, "前面オーバーレイ内の Tab 移動が成立する")
    XCTAssertFalse(
      nameEditor.isDescendant(of: wc.model.content),
      "前面オーバーレイ内 Tab 移動で背面 content へ抜けない")

    wc.showHelp()
    flush(window)
    window.recalculateKeyViewLoop()
    try assertBlockedContentEntryDuringOverlay(
      wc.model.content, in: window, tabEvent: tabEvent, backtabEvent: backtabEvent)

    wc.dismissHelp()
    nextTurn()
    XCTAssertNil(window.keyViewBlockedSubtree?(), "オーバーレイ閉鎖後は進入禁止を解除する")
  }

  @MainActor
  func testOrbeWindowSelectKeyViewUsesFirstResponderAndBlocksInitialFirstResponderEntry() {
    let window = OrbeWindowFake()
    window.isReleasedWhenClosed = false
    window.isKey = true
    holdUntilTestEnds(window)
    addTeardownBlock { MainActor.assumeIsolated { window.contentView = nil } }

    let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let blocked = NSView(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
    let allowedA = KeyLoopProbeView(frame: NSRect(x: 10, y: 200, width: 100, height: 24))
    let allowedB = KeyLoopProbeView(frame: NSRect(x: 10, y: 150, width: 100, height: 24))
    let allowedC = KeyLoopProbeView(frame: NSRect(x: 10, y: 100, width: 100, height: 24))
    let blockedA = KeyLoopProbeView(frame: NSRect(x: 220, y: 200, width: 100, height: 24))
    let blockedB = KeyLoopProbeView(frame: NSRect(x: 220, y: 150, width: 100, height: 24))
    blocked.addSubview(blockedA)
    blocked.addSubview(blockedB)
    for view in [allowedA, allowedB, allowedC, blocked] { root.addSubview(view) }
    window.contentView = root
    root.nextKeyView = allowedA
    allowedA.nextKeyView = allowedB
    allowedB.nextKeyView = blockedA
    blockedA.nextKeyView = blockedB
    blockedB.nextKeyView = allowedC
    allowedC.nextKeyView = root
    window.initialFirstResponder = blockedA
    window.keyViewBlockedSubtree = { blocked }
    XCTAssertTrue(root.nextValidKeyView === allowedA, "前提: contentView の次候補は遮断外")
    XCTAssertTrue(root.previousValidKeyView === allowedC, "前提: contentView の前候補は遮断外")
    XCTAssertTrue(blockedA.nextValidKeyView === blockedB, "前提: blockedA の次候補は遮断内")
    XCTAssertTrue(blockedB.previousValidKeyView === blockedA, "前提: blockedB の前候補は遮断内")

    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.firstResponder === window)
    window.selectNextKeyView(allowedA)
    XCTAssertTrue(
      window.firstResponder === window, "selectNextKeyView は initialFirstResponder への進入を遮断する")
    window.selectPreviousKeyView(allowedB)
    XCTAssertTrue(
      window.firstResponder === window, "selectPreviousKeyView も initialFirstResponder への進入を遮断する")

    XCTAssertTrue(window.makeFirstResponder(allowedA))
    window.selectNextKeyView(blockedA)
    XCTAssertTrue(window.firstResponder === allowedB, "遮断外への前方遷移は遮断内 sender で誤遮断しない")
    window.selectPreviousKeyView(blockedB)
    XCTAssertTrue(window.firstResponder === allowedA, "遮断外への後方遷移は遮断内 sender で誤遮断しない")

    XCTAssertTrue(window.makeFirstResponder(allowedB))
    window.selectNextKeyView(allowedA)
    XCTAssertTrue(window.firstResponder === allowedB, "次候補が遮断内なら遮断外 sender でも遮断する")
    window.initialFirstResponder = allowedA
    XCTAssertTrue(window.makeFirstResponder(nil))
    window.selectNextKeyView(blockedA)
    XCTAssertTrue(window.firstResponder === allowedA, "遮断外の initialFirstResponder 経路は通す")
  }

  @MainActor
  func testSharedFieldEditorDirectTransitionNotifiesFirstResponderChangeAndSuppressesSameHost()
    throws
  {
    let window = OrbeWindowFake()
    window.isReleasedWhenClosed = false
    window.isKey = true
    holdUntilTestEnds(window)
    addTeardownBlock { MainActor.assumeIsolated { window.contentView = nil } }

    let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
    let fieldA = NSTextField(frame: NSRect(x: 20, y: 60, width: 120, height: 24))
    let fieldB = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
    root.addSubview(fieldA)
    root.addSubview(fieldB)
    window.contentView = root

    XCTAssertTrue(window.makeFirstResponder(fieldA))
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertTrue(editor.isFieldEditor, "前提: 共有 field editor が使われる")

    var notifiedHosts: [NSView?] = []
    window.onFirstResponderChange = { responder in
      notifiedHosts.append((responder as? NSTextView)?.delegate as? NSView)
    }

    XCTAssertTrue(window.makeFirstResponder(fieldB))
    XCTAssertTrue(window.firstResponder === editor, "前提: 共有 field editor が使い回される")
    XCTAssertEqual(notifiedHosts.count, 1, "共有 field editor のホスト変化で通知が発火する")
    XCTAssertTrue(notifiedHosts.last.flatMap { $0 } === fieldB)

    XCTAssertTrue(window.makeFirstResponder(fieldA))
    XCTAssertTrue(window.firstResponder === editor, "前提: 同一共有 field editor のまま")
    XCTAssertEqual(notifiedHosts.count, 2, "逆方向の直接遷移でも通知が発火する")
    XCTAssertTrue(notifiedHosts.last.flatMap { $0 } === fieldA)

    XCTAssertTrue(window.makeFirstResponder(fieldA))
    XCTAssertEqual(notifiedHosts.count, 2, "同一ホスト維持時は重複通知しない")
  }

  private func keyEvent(
    _ chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars,
      isARepeat: false, keyCode: keyCode)!
  }

  @MainActor
  private func assertBlockedContentEntryDuringOverlay(
    _ content: NSView, in window: OrbeWindow, tabEvent: NSEvent, backtabEvent: NSEvent
  ) throws {
    let root = try XCTUnwrap(window.contentView)
    let isInContent: (NSView?) -> Bool = { view in
      guard let view else { return false }
      return view === content || view.isDescendant(of: content)
    }
    var probe: NSView?
    var queue: [NSView] = [root]
    while let current = queue.first {
      queue.removeFirst()
      if !isInContent(current)
        && (isInContent(current.nextValidKeyView) || isInContent(current.previousValidKeyView))
      {
        probe = current
        break
      }
      queue.append(contentsOf: current.subviews)
    }
    let edgeHost = try XCTUnwrap(probe, "前提: 前面オーバーレイ外から背面 content へ繋がるキービュー辺が存在する")

    window.makeFirstResponder(nil)
    if isInContent(edgeHost.nextValidKeyView) {
      window.selectKeyView(following: edgeHost)
      assertNotInsideContent(content, in: window, label: "ヘルプ selectKeyView(following:)")
    }
    if isInContent(edgeHost.previousValidKeyView) {
      window.selectKeyView(preceding: edgeHost)
      assertNotInsideContent(content, in: window, label: "ヘルプ selectKeyView(preceding:)")
    }
    for _ in 0..<4 {
      window.selectNextKeyView(nil)
      assertNotInsideContent(content, in: window, label: "ヘルプ selectNextKeyView")
      window.selectPreviousKeyView(nil)
      assertNotInsideContent(content, in: window, label: "ヘルプ selectPreviousKeyView")
      deliverKeyDown(tabEvent, to: window)
      assertNotInsideContent(content, in: window, label: "ヘルプ Tab")
      deliverKeyDown(backtabEvent, to: window)
      assertNotInsideContent(content, in: window, label: "ヘルプ Shift+Tab")
    }
  }

  @MainActor
  private func assertNotInsideContent(
    _ content: NSView, in window: NSWindow, label: String
  ) {
    if let view = window.firstResponder as? NSView {
      XCTAssertFalse(
        view === content || view.isDescendant(of: content),
        "\(label): 前面オーバーレイ表示中に背面 content へ進入した")
    }
  }
}

private final class KeyLoopProbeView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
