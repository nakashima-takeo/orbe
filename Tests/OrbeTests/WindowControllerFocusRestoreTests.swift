import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// タブ切替・workspace 切替のフォーカス復元規則（アクティブタブの surface へ戻る）、
/// surface → WindowController のウィンドウレベル chrome 経路、前面オーバーレイ表示中の
/// キービュー循環（`Tab` / `Shift+Tab`）による背面 `model.content` への進入抑止、および
/// `OrbeWindow` 単体の `keyViewBlockedSubtree`・共有 field editor 遷移通知を守る。
/// WindowControllerWorkspaceTests と同様、実 NSWindow + libghostty ランタイムを使う。
final class WindowControllerFocusRestoreTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    // 言語確定済み（returning user）として起動し、初回言語選択 overlay を出さない。
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  func testWorkspaceSwitchRestoresActiveTabSurface() {
    let wc = WindowController()
    let first = wc.window.firstResponder as! SurfaceView
    wc.createWorkspace(name: "other", rootPath: "/tmp/ws-other")  // workspace 2 へ
    XCTAssertFalse(wc.window.firstResponder === first, "別 workspace ではフォーカスが移っている")
    wc.switchWorkspace(to: 0)  // 元 workspace へ戻る
    XCTAssertTrue(wc.window.firstResponder === first, "workspace 切替でアクティブタブの surface へ戻る")
  }

  /// surface からのウィンドウレベル chrome コマンドが WindowController まで届く
  /// （タブ操作は firstResponder の移動で観測する）。
  func testWindowCommandRoutesSurfaceToWindowController() {
    let wc = WindowController()
    let surface = wc.window.firstResponder as! SurfaceView
    wc.newTab()
    let second = wc.window.firstResponder as! SurfaceView
    XCTAssertFalse(second === surface, "前提: 新タブの surface へフォーカスが移っている")

    second.perform(.prevTab)
    XCTAssertTrue(wc.window.firstResponder === surface, "prevTab が届けば元タブの surface へ戻る")

    surface.perform(.nextTab)
    XCTAssertFalse(wc.window.firstResponder === surface, "nextTab が届けば隣タブの surface へ移る")
  }

  /// 前面オーバーレイ表示中は `OrbeWindow.keyViewBlockedSubtree` が `model.content` への
  /// `Tab` / `Shift+Tab` 進入を抑止しつつオーバーレイ内移動を成立させ、閉鎖後に解除する。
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
    _ = try tab.group.editor.open(docURL, as: .pinned)
    wc.toggleEditorFace()
    window.contentView?.layoutSubtreeIfNeeded()

    // 1. 対の確認: オーバーレイ非表示時は進入禁止サブツリーが nil。
    XCTAssertNil(window.keyViewBlockedSubtree?(), "オーバーレイ非表示時は進入禁止を掛けない")

    // 2. 複数入力欄を持つ前面オーバーレイではオーバーレイ内 Tab 移動が成立し背面 content へ抜けない。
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

    // 3. Tab 消費を持たない前面オーバーレイ（ヘルプ）でも背面 content への進入を遮断する。
    wc.showHelp()
    flush(window)
    window.recalculateKeyViewLoop()
    try assertBlockedContentEntryDuringOverlay(
      wc.model.content, in: window, tabEvent: tabEvent, backtabEvent: backtabEvent)

    // 4. オーバーレイ閉鎖後は進入禁止サブツリーが解除される。
    wc.dismissHelp()
    nextTurn()
    XCTAssertNil(window.keyViewBlockedSubtree?(), "オーバーレイ閉鎖後は進入禁止を解除する")
  }

  /// `OrbeWindow.selectNextKeyView` / `selectPreviousKeyView` は `sender` ではなく常に `firstResponder` を
  /// 判定起点とし、`firstResponder === window` の `initialFirstResponder` 経路でも `keyViewBlockedSubtree`
  /// への進入を遮断する一方、遮断外への遷移は誤遮断せず通す。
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
    // root.nextValidKeyView / previousValidKeyView を共に遮断外にし、initialFirstResponder 経路が抜けると
    // AppKit の素通りで遮断内の initialFirstResponder へ進入して必ず落ちる構造にする。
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

    // 1. firstResponder === window では遮断外 sender を渡しても遮断内 initialFirstResponder へ進入しない。
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.firstResponder === window)
    window.selectNextKeyView(allowedA)
    XCTAssertTrue(
      window.firstResponder === window, "selectNextKeyView は initialFirstResponder への進入を遮断する")
    window.selectPreviousKeyView(allowedB)
    XCTAssertTrue(
      window.firstResponder === window, "selectPreviousKeyView も initialFirstResponder への進入を遮断する")

    // 2. firstResponder 起点で遮断外へ移る遷移は、遮断内 sender を渡しても誤遮断しない。
    XCTAssertTrue(window.makeFirstResponder(allowedA))
    window.selectNextKeyView(blockedA)
    XCTAssertTrue(window.firstResponder === allowedB, "遮断外への前方遷移は遮断内 sender で誤遮断しない")
    window.selectPreviousKeyView(blockedB)
    XCTAssertTrue(window.firstResponder === allowedA, "遮断外への後方遷移は遮断内 sender で誤遮断しない")

    // 3. firstResponder 起点で遮断内へ進む遷移は遮断外 sender でも遮断し、遮断外 initialFirstResponder は通す。
    XCTAssertTrue(window.makeFirstResponder(allowedB))
    window.selectNextKeyView(allowedA)
    XCTAssertTrue(window.firstResponder === allowedB, "次候補が遮断内なら遮断外 sender でも遮断する")
    window.initialFirstResponder = allowedA
    XCTAssertTrue(window.makeFirstResponder(nil))
    window.selectNextKeyView(blockedA)
    XCTAssertTrue(window.firstResponder === allowedA, "遮断外の initialFirstResponder 経路は通す")
  }

  /// 共有 field editor（`isFieldEditor == true`）を使う `NSTextField` 間の直接 `makeFirstResponder` 遷移で
  /// `onFirstResponderChange` が発火し、同一ホストへの再遷移では重複抑止される。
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

    // 1. fieldA → fieldB の直接遷移で共有 field editor のホスト変化を通知する。
    XCTAssertTrue(window.makeFirstResponder(fieldB))
    XCTAssertTrue(window.firstResponder === editor, "前提: 共有 field editor が使い回される")
    XCTAssertEqual(notifiedHosts.count, 1, "共有 field editor のホスト変化で通知が発火する")
    XCTAssertTrue(notifiedHosts.last.flatMap { $0 } === fieldB)

    // 2. fieldB → fieldA の逆遷移でも発火する。
    XCTAssertTrue(window.makeFirstResponder(fieldA))
    XCTAssertTrue(window.firstResponder === editor, "前提: 同一共有 field editor のまま")
    XCTAssertEqual(notifiedHosts.count, 2, "逆方向の直接遷移でも通知が発火する")
    XCTAssertTrue(notifiedHosts.last.flatMap { $0 } === fieldA)

    // 3. 同一ホストへの再 makeFirstResponder では重複通知しない。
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
