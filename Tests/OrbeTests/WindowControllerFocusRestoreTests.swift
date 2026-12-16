import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// タブ切替・workspace 切替のフォーカス復元規則（アクティブタブの surface へ戻る）、
/// surface → WindowController のウィンドウレベル chrome 経路、および前面オーバーレイ表示中の
/// キービュー循環（`Tab` / `Shift+Tab`）による背面 `model.content` への進入抑止を守る。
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
