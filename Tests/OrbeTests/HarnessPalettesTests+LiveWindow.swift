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
    let wc = env.wc
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try XCTUnwrap(env.stream.focusCoordinator.composerTextView)
    let field = try openModelPopoverSearchField(in: env, excluding: composer)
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

  /// 実窓の `performKeyEquivalent` 経由の `⌘R` は、通常画面ではタブ改名を発火させ、別オーバーレイと
  /// モデルポップオーバー検索欄の IME 変換中は素通ししてどちらも発火させず、非変換時のみ候補取得を起動する。
  /// リピートと対象 0 件時もモデルポップオーバー表示中は消費し、背面タブ改名は一切発火させない。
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

    let composer = try XCTUnwrap(env.stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    let commandR = try makeCommandREvent(isRepeat: false)
    let commandRRepeat = try makeCommandREvent(isRepeat: true)

    // 1. 通常画面の ⌘R は背面タブ改名を発火させ、別オーバーレイ表示中はどちらも発火させない。
    XCTAssertTrue(window.performKeyEquivalent(with: commandR), "通常画面の ⌘R はタブ改名へ届く")
    XCTAssertNotNil(wc.statusModel.editingIndex, "通常画面の ⌘R でタブ改名が発火する")
    XCTAssertTrue(probeProvider.calls.get().isEmpty, "通常画面の ⌘R では候補取得を起動しない")
    wc.endTabRename()
    XCTAssertNil(wc.statusModel.editingIndex)

    wc.showHarnessUsagePopover(for: env.tab)
    XCTAssertFalse(window.performKeyEquivalent(with: commandR), "別オーバーレイ表示中は ⌘R を奪わない")
    XCTAssertNil(wc.statusModel.editingIndex, "別オーバーレイ表示中は背面タブ改名が発火しない")
    wc.dismissPalette()

    // 2. モデルポップオーバー表示中、検索欄 IME 変換中は素通しし、候補取得もタブ改名も発火しない。
    let field = try openModelPopoverSearchField(in: env, excluding: composer)
    field.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(window.performKeyEquivalent(with: commandR), "IME 変換中の ⌘R は素通しする")
    nextTurn()
    XCTAssertNil(wc.statusModel.editingIndex, "IME 変換中も背面タブ改名は発火しない")
    XCTAssertEqual(wc.harnessRuntime.modelProbeStore.status(for: .codex), .idle)
    XCTAssertTrue(probeProvider.calls.get().isEmpty)

    // 3. 非変換時: リピートは消費して実行せず、通常打鍵で未取得 codex の取得を起動しタブ改名は発火しない。
    field.unmarkText()
    XCTAssertTrue(window.performKeyEquivalent(with: commandRRepeat), "リピートは窓境界で消費する")
    nextTurn()
    XCTAssertNil(wc.statusModel.editingIndex, "リピート時に背面タブ改名は発火しない")
    XCTAssertEqual(wc.harnessRuntime.modelProbeStore.status(for: .codex), .idle, "リピートでは取得を起動しない")
    XCTAssertTrue(probeProvider.calls.get().isEmpty, "リピートでは取得を起動しない")

    XCTAssertTrue(window.performKeyEquivalent(with: commandR), "非変換時の ⌘R を窓境界で受理する")
    XCTAssertNil(wc.statusModel.editingIndex, "モデルポップオーバー表示中の ⌘R で背面タブ改名は発火しない")
    pumpMain(
      until: { probeProvider.calls.get().map(\.kind) == [.codex] },
      "未取得 codex のプローブが起動する")

    // 4. 対象 0 件でもポップオーバー表示中は消費し、背面タブ改名も追加取得も起こさない。
    wc.model.harnessModelPalette?.sync()
    XCTAssertTrue(window.performKeyEquivalent(with: commandR), "対象 0 件でもポップオーバー表示中は消費する")
    nextTurn()
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    XCTAssertNil(wc.statusModel.editingIndex, "対象 0 件でも背面タブ改名は発火しない")
    XCTAssertEqual(probeProvider.calls.get().map(\.kind), [.codex], "追加プローブは起動しない")
  }

  private func openModelPopoverSearchField(
    in env: LivePaletteWindow,
    excluding composer: NSTextView
  ) throws -> NSTextView {
    env.wc.showHarnessModelPalette(for: env.tab)
    pumpMain(
      until: {
        env.window.contentView?.layoutSubtreeIfNeeded()
        guard let field = env.window.firstResponder as? NSTextView else { return false }
        return field !== composer
      },
      timeout: Support.timeout, "モデルポップオーバーの検索欄へフォーカスが移る")
    return try XCTUnwrap(env.window.firstResponder as? NSTextView)
  }

  private func makeCommandREvent(isRepeat: Bool) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: isRepeat,
        keyCode: 15))
  }
}
