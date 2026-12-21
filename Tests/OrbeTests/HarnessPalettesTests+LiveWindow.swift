import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` 上のカード直結ポップオーバーの寿命——過去ログ閲覧・非ライブ化をまたぐ Usage ポップオーバーの
/// 継続と一時エラーの消去、`⌘M` 閉鎖の変換中保護——を守る。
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

  /// モデルポップオーバーの `⌘R` は、非表示・別オーバーレイ・検索欄の IME 変換中は素通しし、
  /// 非変換時のみ候補取得を起動する。リピートと対象 0 件時は実行せずイベントだけを消費して背面へ漏らさない。
  func testCommandRFetchesInModelPopoverRespectsIMEAndRepeatAndConsumesNoOp() throws {
    let probeProvider = StubHarnessModelProbeProvider()
    let gate = AsyncGate()
    probeProvider.gates.set([gate])
    HarnessModelProbeProviderFactory.makeOverride = { probeProvider }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    SettingsPersistence.saveGlobal(global)

    let env = try makeLivePaletteWindow("ws-cmd-r")
    let (wc, window) = (env.wc, env.window)
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let commandR = try makeCommandREvent(isRepeat: false)
    let commandRRepeat = try makeCommandREvent(isRepeat: true)

    // 1. ポップオーバー非表示時および別オーバーレイ表示時は素通しする。
    XCTAssertFalse(wc.handleOverlayKey(commandR), "非表示時は ⌘R を奪わない")
    wc.showHarnessUsagePopover(for: env.tab)
    XCTAssertFalse(wc.handleOverlayKey(commandR), "別オーバーレイ表示中は ⌘R を奪わない")
    wc.dismissPalette()

    // 2. モデルポップオーバー表示中、検索欄 IME 変換中は素通しして取得しない。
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
    field.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(wc.handleOverlayKey(commandR), "IME 変換中の ⌘R は素通しする")
    nextTurn()
    XCTAssertEqual(wc.harnessRuntime.modelProbeStore.status(for: .codex), .idle)
    XCTAssertTrue(probeProvider.calls.get().isEmpty)

    // 3. 非変換時: リピートは消費して実行せず、通常打鍵で未取得 codex の取得を起動する。
    field.unmarkText()
    XCTAssertTrue(wc.handleOverlayKey(commandRRepeat), "リピートは消費する")
    nextTurn()
    XCTAssertEqual(wc.harnessRuntime.modelProbeStore.status(for: .codex), .idle, "リピートでは取得を起動しない")
    XCTAssertTrue(probeProvider.calls.get().isEmpty, "リピートでは取得を起動しない")

    XCTAssertTrue(wc.handleOverlayKey(commandR), "非変換時の ⌘R を受理する")
    pumpMain(
      until: { probeProvider.calls.get().map(\.kind) == [.codex] },
      "未取得 codex のプローブが起動する")

    // 4. 対象 0 件（全未取得が取得中／絞り込み一致なし）でもポップオーバー表示中は消費して背面へ漏らさない。
    wc.model.harnessModelPalette?.sync()
    XCTAssertTrue(wc.handleOverlayKey(commandR), "対象 0 件でもポップオーバー表示中は消費する")
    nextTurn()
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    XCTAssertEqual(probeProvider.calls.get().map(\.kind), [.codex], "追加プローブは起動しない")
  }

  private func makeCommandREvent(isRepeat: Bool) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: isRepeat,
        keyCode: 15))
  }
}
