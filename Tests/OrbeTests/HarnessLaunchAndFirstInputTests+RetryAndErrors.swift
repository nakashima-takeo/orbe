import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 非選択新規ハーネス起動の即時起床、`HarnessTabBody.materialize()` の `.dormant` 専用化と `rebind` 消去、
/// `retryHarnessConnect(for:)` の全分岐（`.dormant` ガード・`.saved`・`.failed`）と `.conversationNotFound` のドラフト待機、
/// および `HarnessConnectFailure` の全種未導入分離・エラー詳細無害化契約を守る。
///
/// 壊れると何が起きるか。非選択起動タブが休眠のまま接続開始されない。遷移済みタブの `materialize()` で
/// 未消費 `rebind` が再発火して稼働中ハブを壊す。接続失敗や `.fatal` からの再試行が動かない。
/// 外部 ACP の制御文字・ANSI・過大エラーが UI 境界へ素通りし、全種未導入が `claude` 固定誤案内になる。
extension HarnessLaunchAndFirstInputTests {
  /// 非選択新規起動（`selects: false`）が選択を変えずに即起床・接続・`firstInput` 送信し、
  /// `HarnessTabBody.materialize()` は `.dormant` 専用で遷移後は未消費 `rebind` を再発火させない。
  func testUnselectedFreshLaunchStartsImmediatelyAndMaterializeIsDormantOnly() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let existingTab = try XCTUnwrap(wc.current.tabs.first)
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say bg-unselected", selects: false))
    let bgTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)

    XCTAssertTrue(wc.activeTab === existingTab, "selects: false は選択タブを変更しない")
    XCTAssertTrue(bgTab.activated, "selects: false の新規起動も即座に activated になる")
    XCTAssertEqual(wc.current.dormantAgentCount(), 0, "新規起動タブは休眠計上に含めない")
    pumpMain(
      until: {
        guard case .live(let hub) = bgBody.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "selects: false の新規起動が即接続され firstInput が送信される")
    guard case .live(let hub) = bgBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("bg-unselected"))

    wc.select(.tab(bgTab))
    nextTurn()
    guard case .live(let afterSelectHub) = bgBody.binding else {
      return XCTFail("選択後も .live を維持するべき")
    }
    XCTAssertTrue(afterSelectHub === hub, "後続選択で二重起動しない")

    assertMaterializeDormantOnlyAndClearsRebind(liveHub: hub)
  }

  /// `retryHarnessConnect(for:)` の `.dormant` 抑止・`.saved` 失敗再試行・`.failed` 再試行、
  /// および `loadAndBindConversation` の `.conversationNotFound` が接続せずドラフト待機になることを検証する。
  func testRetryHarnessConnectCoversDormantGuardSavedFailedAndMissingWaitsInDraft() throws {
    let savedId = UUID()
    let missingId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, title: "再開対象")

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [
            .terminal(cwd: repo.root),
            .harness(cwd: repo.root, conversationId: savedId),
            .harness(cwd: repo.root, conversationId: missingId),
          ])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let savedTab = wc.current.tabs[1]
    let savedBody = try XCTUnwrap(savedTab.harnessBody)
    let missingTab = wc.current.tabs[2]
    let missingBody = try XCTUnwrap(missingTab.harnessBody)

    // 1. 未起床タブへの retryHarnessConnect は tab.activated ガードで no-op（.fresh でも開始しない）。
    XCTAssertFalse(savedTab.activated)
    wc.retryHarnessConnect(for: savedTab)
    nextTurn()
    XCTAssertFalse(savedTab.activated, "未起床 .dormant は retryHarnessConnect で起床しない")
    XCTAssertFalse(savedBody.isConnecting)
    guard case .dormant = savedBody.binding else { return XCTFail(".dormant を維持するべき") }
    savedBody.binding = .fresh()
    wc.retryHarnessConnect(for: savedTab)
    nextTurn()
    XCTAssertFalse(savedTab.activated, "未起床タブは .fresh でも retryHarnessConnect で起床しない")
    XCTAssertFalse(savedBody.isConnecting, "tab.activated ガード単独で接続開始を抑止する")
    savedBody.binding = .dormant

    // 2. .saved 失敗 → アダプタ設定後に retryHarnessConnect で .live 復帰。
    try verifySavedAndFatalRetry(tab: savedTab, body: savedBody, in: wc)

    // 3. DB 未発見（.conversationNotFound）の休眠タブ選択 → 接続せず 0 ターン目ドラフトで待機する。
    wc.select(.tab(missingTab))
    pumpMain(until: { missingBody.draftConfig != nil }, ".conversationNotFound 後にドラフトへ着地する")
    XCTAssertEqual(missingBody.draftConfig?.kind, .claude, "既定 CLI 設定を未明示の初期値に使う")
    XCTAssertNil(missingBody.connectFailure)
    XCTAssertFalse(missingBody.isConnecting, "空会話の復元は外部プロセスを起動しない")
    XCTAssertNil(wc.harnessHubRegistry.activeHub(for: missingId.uuidString))
    XCTAssertEqual(missingBody.hostView.streamModel?.screenMode, .draft)
  }

  private struct RawLocalizedError: LocalizedError {
    let errorDescription: String?
  }

  /// `HarnessConnectFailure.from(_:)` は全種未導入（`nil`）と特定種別未導入を区別し、
  /// `.other` の ANSI・制御文字・Bidi・過大文字列を無害化＋上限化し、空落ち時は汎用文言へ落とす。
  func testHarnessConnectFailureDistinguishesNoAdapterAndSanitizesOtherErrors() {
    let noAdapter = HarnessConnectFailure.from(HarnessAdapterError.noAdapterInstalled)
    let claudeMissing = HarnessConnectFailure.from(HarnessAdapterError.adapterNotInstalled(.claude))
    XCTAssertEqual(noAdapter, .adapterNotInstalled(nil))
    XCTAssertEqual(claudeMissing, .adapterNotInstalled(.claude))
    XCTAssertNotEqual(noAdapter.localizedMessage, claudeMissing.localizedMessage)
    XCTAssertFalse(noAdapter.localizedMessage.contains("claude"))
    XCTAssertTrue(claudeMissing.localizedMessage.contains("claude"))

    let dirty = "\u{1B}[31m赤エラー\u{1B}[0m\u{1B}]0;osc-title\u{07}\u{202E}bidi\u{0007}\n改行"
    let sanitized = HarnessConnectFailure.from(
      HarnessACPError.rpcError(method: "initialize", code: -1, message: dirty))
    guard case .other(let cleaned) = sanitized else { return XCTFail(".other を期待") }
    assertSanitizedError(
      cleaned, forbiddenTokens: ["osc-title"], expectedTokens: ["赤エラー", "bidi", "改行"])

    let huge = String(repeating: "あ", count: 20_000)
    guard
      case .other(let capped) = HarnessConnectFailure.from(
        HarnessACPError.rpcError(method: "initialize", code: -1, message: huge))
    else { return XCTFail(".other を期待") }
    XCTAssertLessThanOrEqual(capped.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
    XCTAssertFalse(capped.isEmpty)

    let emptyAfterClean = "\u{1B}[31m\u{202E}\u{0007}   \n\t"
    XCTAssertEqual(
      HarnessConnectFailure.from(RawLocalizedError(errorDescription: emptyAfterClean)),
      .other("接続に失敗しました。"),
      "無害化後に空文字へ落ちたら汎用失敗文言へフォールバックする")
  }

  /// 外部 ACP の異常終了 `stderrTail`（`onTopSessionExited`）および `HarnessTabBody` への直接 `.fatal` 理由が、
  /// 単一行・ANSI/OSC/制御文字/Bidi 除去・500 スカラー上限・空落ちフォールバック契約を統一して満たす。
  func testFatalExitAndTabBodySanitizeReasonAndFallbackWhenEmpty() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    var callbackFatals: [String] = []
    var eventFatals: [String] = []

    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(onFatal: { callbackFatals.append($0) }))
    }
    _ = hub.addObserver {
      if case .fatal(let msg) = $0 { eventFatals.append(msg) }
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: repo.root, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)

    let dirty =
      "\u{1B}[31m赤異常\u{1B}[0m\u{1B}]0;osc-fatal\u{07}\u{202E}bidi\u{0007}"
      + String(repeating: "あ", count: 600)
    hub.submitHuman("!crash 1 \(dirty)")
    pumpMain(
      until: {
        if case .failed = body.binding { return !callbackFatals.isEmpty && !eventFatals.isEmpty }
        return false
      },
      "異常終了で onFatal / .fatal / HarnessTabBody.failed へ着地")
    guard case .failed(let bodyMessage, _) = body.binding else { return XCTFail(".failed を期待") }
    for msg in [try XCTUnwrap(callbackFatals.first), try XCTUnwrap(eventFatals.first), bodyMessage]
    {
      assertSanitizedError(msg, forbiddenTokens: ["osc-fatal"], expectedTokens: ["赤異常", "bidi"])
    }

    // HarnessTabBody 自身の .fatal 経路でも生テキスト無害化と空落ちフォールバックが独立して機能する。
    let directHub = try Support.awaitMain { try await registry.openNew(Support.makeOptions()) }
    let directId = try XCTUnwrap(UUID(uuidString: directHub.conversationId))
    let dirtyBody = HarnessTabBody(
      conversationId: directId, cwd: repo.root, hostView: HarnessTabHostView(), binding: .fresh())
    defer { dirtyBody.detachForClose() }
    dirtyBody.attachHub(directHub)
    directHub.notify(
      .fatal(
        "\u{1B}[31m直異常\u{1B}[0m\u{1B}]0;osc-fatal\u{07}\u{202E}\u{0007}\n"
          + String(repeating: "い", count: 600)))
    guard case .failed(let directCleaned, _) = dirtyBody.binding else {
      return XCTFail(".failed を期待")
    }
    assertSanitizedError(directCleaned, forbiddenTokens: ["osc-fatal"], expectedTokens: ["直異常"])

    let emptyBody = HarnessTabBody(
      conversationId: directId, cwd: repo.root, hostView: HarnessTabHostView(), binding: .fresh())
    defer { emptyBody.detachForClose() }
    emptyBody.attachHub(directHub)
    directHub.notify(.fatal("\u{1B}[31m\u{202E}\u{0007}   \n\t"))
    guard case .failed(let fallbackMessage, _) = emptyBody.binding else {
      return XCTFail(".failed を期待")
    }
    XCTAssertEqual(fallbackMessage, "ACP プロセスが終了しました。", "空落ち時は汎用文言へフォールバック")
  }

  /// `WindowController.showSettingsPalette()` は初回 CLI 検出完了前の `hasResolvedCatalog == false` で
  /// 検出中表示・確定抑止を維持し、開いたまま初回検出が完了すると候補一覧と `●` へ自動追随する。
  func testShowSettingsPalettePreservesPendingInitialDetectionUntilCatalogResolves() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let previousPATH = ShellPATH.shared
    ShellPATH.shared = ShellPATH(probe: {
      entered.signal()
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    })
    defer {
      release.signal()
      ShellPATH.shared = previousPATH
    }

    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.finalizeHarnessForTermination() }

    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "前提: 初回検出 probe 到達")
    nextTurn()
    XCTAssertFalse(wc.agentLauncher.hasResolvedCatalog, "前提: ターン経過後も初回検出未完了")

    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    let agentRow = try XCTUnwrap(palette.rootRowIndex(for: .defaultAgent))
    XCTAssertTrue(palette.isDetectingAgent)
    XCTAssertNil(palette.resolvedAgent, "初回検出完了前はハーネスへ自動確定しない")
    XCTAssertTrue(palette.render.rows[agentRow].label.contains("CLI を検出中…"))

    palette.render.selected = agentRow
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows.map(\.label), ["CLI を検出中…"])
    XCTAssertEqual(palette.render.rows.map(\.enabled), [false])
    palette.render.onActivate()
    XCTAssertNil(wc.settingsStore.global[SettingKeys.defaultAgent], "検出待ち中は Enter 確定不可")
    XCTAssertEqual(palette.render.rows.map(\.enabled), [false])

    // 設定パレット（.agent 面）を開いたまま初回検出完了 → 閉じ直さず自動追随する。
    release.signal()
    pumpMain(
      until: {
        wc.agentLauncher.hasResolvedCatalog
          && AppStatePersistence.load()?.cachedShellPath == "/usr/bin:/bin"
      },
      "初回検出完了とキャッシュ反映")
    XCTAssertFalse(palette.isDetectingAgent)
    XCTAssertEqual(palette.resolvedAgent, "harness")
    XCTAssertEqual(palette.render.rows.map(\.label), ["● harness"])
    XCTAssertEqual(palette.render.rows.map(\.enabled), [true])
    XCTAssertEqual(palette.render.selected, 0)
    palette.render.onEscape()
    XCTAssertTrue(palette.render.rows[agentRow].label.contains("harness"))
    wc.dismissPalette()
  }

  // MARK: - Helpers

  private func assertSanitizedError(
    _ message: String,
    forbiddenTokens: [String],
    expectedTokens: [String],
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    for forbidden in ["\u{1B}", "[31m", "\u{202E}", "\u{0007}", "\n"] + forbiddenTokens {
      XCTAssertFalse(message.contains(forbidden), "禁止トークン \(forbidden) を除去", file: file, line: line)
    }
    XCTAssertLessThanOrEqual(
      message.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit, file: file, line: line)
    for token in expectedTokens {
      XCTAssertTrue(
        message.contains(token), "可視本文 \(token) を保持: \(message)", file: file, line: line)
    }
  }

  private func verifySavedAndFatalRetry(
    tab: WorkspaceTab,
    body: HarnessTabBody,
    in wc: WindowController
  ) throws {
    wc.select(.tab(tab))
    pumpMain(
      until: { body.connectFailure == .adapterNotInstalled(.claude) && !body.isConnecting },
      "明示 claude 未導入で .saved(failure: .adapterNotInstalled(.claude)) に着地")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertFalse(body.isConnecting, "前提: 手動 retryHarnessConnect 前に自動再接続が走っていない")
    wc.retryHarnessConnect(for: tab)
    pumpMain(
      until: {
        if case .live = body.binding { return true }
        return false
      },
      ".saved 失敗から retryHarnessConnect で .live へ復帰")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }

    hub.submitHuman("!crash 1 retry-fatal")
    pumpMain(
      until: {
        if case .failed = body.binding { return true }
        return false
      },
      ".fatal により .failed へ遷移")

    wc.retryHarnessConnect(for: tab)
    pumpMain(
      until: {
        if case .live = body.binding { return true }
        return false
      },
      ".failed から retryHarnessConnect で DB 再読込＋.live へ再接続")
  }

  private func assertMaterializeDormantOnlyAndClearsRebind(liveHub: HarnessHub) {
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let saved = HarnessSavedConversation(
      id: UUID().uuidString, cwd: repo.root, workspaceId: UUID(), workspaceRootPath: repo.root,
      title: "saved", createdAt: now, updatedAt: now, closure: nil, sessions: [])

    // 対の検証: 素の .dormant は materialize() で 1 回だけ発火する。
    var dormantCalls = 0
    let dormant = HarnessTabBody(
      conversationId: UUID(), cwd: repo.root, hostView: HarnessTabHostView(), binding: .dormant,
      rebind: { _ in dormantCalls += 1 })
    defer { dormant.detachForClose() }
    dormant.materialize()
    dormant.materialize()
    XCTAssertEqual(dormantCalls, 1, "対の検証: 素の .dormant は materialize() で 1 回だけ発火")

    // .fresh に rebind を渡しても materialize() は発火しない。
    var nonDormantCalls = 0
    let fresh = HarnessTabBody(
      conversationId: UUID(), cwd: repo.root, hostView: HarnessTabHostView(), binding: .fresh(),
      rebind: { _ in nonDormantCalls += 1 })
    defer { fresh.detachForClose() }
    fresh.materialize()
    XCTAssertEqual(nonDormantCalls, 0, ".fresh は materialize() 対象外")

    // beginConnectTask / applySavedConversation / attachHub / detachForClose は未消費 rebind を消去する。
    let actions: [(HarnessTabBody) -> Void] = [
      { $0.beginConnectTask { _ in Task { @MainActor in } } },
      { $0.applySavedConversation(saved) },
      { $0.attachHub(liveHub) },
      { $0.detachForClose() },
    ]
    for action in actions {
      var calls = 0
      let id = UUID(uuidString: liveHub.conversationId) ?? UUID()
      let body = HarnessTabBody(
        conversationId: id, cwd: repo.root, hostView: HarnessTabHostView(), binding: .dormant,
        rebind: { _ in calls += 1 })
      defer { body.detachForClose() }
      action(body)
      body.binding = .dormant
      body.materialize()
      XCTAssertEqual(calls, 0, "遷移メソッド通過後は rebind が消去され materialize() で再発火しない")
    }
  }

  private func seedSavedConversation(id: UUID, cwd: String, title: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: title, createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
  }
}
