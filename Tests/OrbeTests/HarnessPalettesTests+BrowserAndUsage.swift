import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` 上のカード直結ポップオーバーの寿命——全面ブラウザ下の 4 入口遮断と遷移時の閉鎖、
/// 過去ログ閲覧・非ライブ化をまたぐ Usage ポップオーバーの継続と一時エラーの消去、`⌘M` 閉鎖の変換中保護——を守る。
extension HarnessPalettesTests {
  struct LivePaletteWindow {
    let wc: WindowController
    let window: OrbeWindowFake
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let stream: HarnessStreamModel
    let hub: HarnessHub
    let dir: String
  }

  /// 端末タブ 1 枚の workspace に、稼働中ハブへ接続したハーネスタブを開いて前面に置く。
  func makeLivePaletteWindow(
    _ name: String,
    contextProvider: StubHarnessContextProvider? = nil
  ) throws -> LivePaletteWindow {
    let dir = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "ws", rootPath: dir.path, activeTab: 0, tabs: [.terminal(cwd: dir.path)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir.path, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.cancelResumeTask()
    let provider = contextProvider ?? StubHarnessContextProvider()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dir.path,
          workspaceId: wc.current.id, workspaceRootPath: dir.path,
          contextProvider: provider, store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    flush(window)
    return LivePaletteWindow(
      wc: wc, window: window, tab: tab, body: body, stream: stream, hub: hub, dir: dir.path)
  }

  /// 全面ブラウザの間は 4 種とも開かず、開いている間に全面ブラウザへ移ると閉じる。右シートでは閉じない。
  func testFullBrowserBlocksAndClosesEveryHarnessPopover() throws {
    let env = try makeLivePaletteWindow("ws-browser")
    let (wc, tab) = (env.wc, env.tab)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let entries: [(AppShellModel.Overlay, (WorkspaceTab) -> Void)] = [
      (.harnessModelPalette, wc.showHarnessModelPalette),
      (.harnessApprovalPolicyPalette, wc.showHarnessApprovalPolicyPalette),
      (.harnessSessionsPalette, wc.showHarnessSessionsPalette),
      (.harnessUsagePopover, wc.showHarnessUsagePopover),
    ]

    for (overlay, show) in entries {
      show(tab)
      XCTAssertEqual(wc.model.overlay, overlay, "前提: 全面ブラウザでなければ \(overlay) を開ける")
      wc.setBrowserMode(.full, animated: false, focusingBrowser: false)
      XCTAssertEqual(wc.model.overlay, .none, "全面ブラウザへの遷移で \(overlay) を閉じる")
      XCTAssertNil(env.stream.activePopoverKind, "閉じたポップオーバーのトリガーに開状態を残さない")
      show(tab)
      XCTAssertEqual(wc.model.overlay, .none, "全面ブラウザの間は \(overlay) を開かない")
      wc.setBrowserMode(.closed, animated: false)
    }

    wc.showHarnessModelPalette(for: tab)
    wc.setBrowserMode(.sheet, animated: false, focusingBrowser: false)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette, "右シートのブラウザでは閉じない")
    wc.dismissPalette()
  }

  /// Usage ポップオーバーは会話の非ライブ化をまたいで開いたままで、過去ログ閲覧中も開ける。
  /// 非ライブ化は閉じたあとの切替失敗の一時エラーを消し、別オーバーレイへの差し替えは Usage のモデルを解放する。
  func testUsagePopoverSurvivesNonLiveAndSavedLogWhileTransientErrorClears() throws {
    let env = try makeLivePaletteWindow("ws-usage")
    let (wc, tab, body, stream) = (env.wc, env.tab, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    wc.showHarnessUsagePopover(for: tab)
    XCTAssertEqual(stream.activePopoverKind, .usage)
    stream.presentTransientHandoffError("親 CLI を切り替えられませんでした。")
    body.binding = .failed("process exited")
    XCTAssertFalse(stream.isLive, "前提: 会話が非ライブになった")
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover, "非ライブ化でも Usage ポップオーバーは閉じない")
    XCTAssertNil(stream.transientHandoffError, "非ライブ化で一時エラーを消す")

    wc.showHelp()
    XCTAssertNil(wc.model.harnessUsagePopover, "別オーバーレイへの差し替えで Usage のモデルを解放する")
    wc.dismissPalette()

    let stamp = Date(timeIntervalSince1970: 1_000)
    body.applySavedConversation(
      HarnessSavedConversation(
        id: body.conversationId.uuidString, cwd: env.dir, workspaceId: wc.current.id,
        workspaceRootPath: env.dir, title: "過去会話", createdAt: stamp, updatedAt: stamp,
        closure: nil,
        sessions: [
          HarnessSavedSession(
            id: "s1", seq: 1, kind: .codex, parentId: nil, role: nil, roleSource: nil,
            model: "gpt-5.4", agentSessionId: "a1", entries: [])
        ]))
    wc.showHarnessUsagePopover(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessUsagePopover, "過去ログ閲覧中も Usage ポップオーバーを開ける")
    let state = try XCTUnwrap(wc.model.harnessUsagePopover).target.readState()
    XCTAssertEqual(state.activeKind, .codex, "過去ログの CLI の使用量を示す")
    XCTAssertNil(state.contextUsage, "過去ログ閲覧ではコンテキスト使用量を出さない")
  }

  /// 開いているモデルポップオーバーの `⌘M` は、検索欄が変換中なら IME へ任せて閉じない。
  func testCommandMDoesNotCloseModelPopoverWhileSearchFieldIsComposing() throws {
    let env = try makeLivePaletteWindow("ws-ime")
    let (wc, window) = (env.wc, env.window)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try XCTUnwrap(env.stream.focusCoordinator.composerTextView)
    wc.showHarnessModelPalette(for: env.tab)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let field = window.firstResponder as? NSTextView else { return false }
        return field !== composer
      },
      timeout: Support.timeout, "モデルポップオーバーの検索欄へフォーカスが移る")
    let field = try XCTUnwrap(window.firstResponder as? NSTextView)
    let commandM = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false,
        keyCode: 46))

    field.setMarkedText(
      "も", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(wc.handleOverlayKey(commandM), "変換中の ⌘M は IME へ任せる")
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)

    field.unmarkText()
    XCTAssertTrue(wc.handleOverlayKey(commandM))
    XCTAssertEqual(wc.model.overlay, .none)
  }
}
