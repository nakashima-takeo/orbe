import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスタブの全 6 結合状態（`.dormant`/`.fresh`/`.saved`/`.live`/`.failed`/`.unavailable`）の画面写像、
/// `WindowController` のアクション結線、`HarnessGroupTracker.GroupSnapshot`、および
/// `HarnessStreamEntryMapper` 全 22 確定種＋3 進行中種の網羅写像・境界規則を守る。
///
/// 壊れると何が起きるか。アダプタ未導入や接続失敗の案内・ボタンが欠落し、接続試行中に過去の失敗表示が
/// 画面を覆い隠す。過去ログ閲覧や致命終了直後の履歴表示が崩れる。初回接続や通常完了がノイズ行になり、
/// 子報告の `開く ›` や組進捗 `X/Y` が同名組再利用・再オープン・過去ログ閲覧で誤表示される。
@MainActor
final class HarnessStreamStateAndMappingTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// 全 6 結合状態・`isConnecting` 優先・`pendingFirstInput` 保持・`.failed` スナップショット有無・
  /// `.unavailable` 3 種が一貫して正しい `screenMode` とバナーへ写像される。
  func testAllSixBindingsMapToExpectedScreenModesAndConnectingPriority() throws {
    let convId = UUID()
    let body = HarnessTabBody(
      conversationId: convId, cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .dormant)
    defer { body.detachForClose() }
    let model = HarnessStreamModel(body: body)
    body.onChange = { [weak model] change in
      MainActor.assumeIsolated { model?.handleBodyChange(change) }
    }

    XCTAssertEqual(model.screenMode, .statePanel(.dormant))
    verifyFreshStatesAndConnectingPriority(body: body, model: model)
    verifySavedStatesAndConnectingPriority(body: body, model: model, convId: convId)
    try verifyLiveFailedAndUnavailableStates(body: body, model: model, convId: convId)
  }

  /// `WindowController.wireHarnessBody` の `actions` 結線により、`onOpenAdapterSettings` で設定パレットが開き、
  /// `onRetryConnect` で未接続ハーネスタブの接続再試行が起動する。
  func testWindowControllerWiresAdapterSettingsAndRetryActions() throws {
    let dir = TestScratch.caseDir.path
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let gate = AsyncGate()
    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window) { _, _, _, _ in
      _ = await gate.wait(resumeOnCancel: true)
      throw CancellationError()
    }
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let model = try XCTUnwrap(body.hostView.streamModel)

    // 1. onOpenAdapterSettings が設定パレットを開く。
    XCTAssertEqual(wc.model.overlay, .none)
    model.actions.onOpenAdapterSettings(.codex)
    XCTAssertEqual(wc.model.overlay, .settingsPalette, "アダプタ設定ボタンが設定パレットを開く")
    wc.dismissPalette()

    // 2. .saved(failure:) から onRetryConnect を呼ぶと隔離モック経由で再開接続タスクが起動する。
    body.cancelResumeTask()
    let stamp = Date(timeIntervalSince1970: 1_000)
    let saved = HarnessSavedConversation(
      id: body.conversationId.uuidString, cwd: dir, workspaceId: wc.current.id,
      workspaceRootPath: dir, title: "再開対象", createdAt: stamp, updatedAt: stamp, closure: nil,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", agentSessionId: "a1", entries: [.message(text: "過去")])
      ])
    body.applySavedConversation(saved, failure: .other("temporary failure"))
    XCTAssertFalse(body.isConnecting)
    XCTAssertFalse(gate.hasEntered)
    model.actions.onRetryConnect()
    pumpMain(
      until: { gate.hasEntered && body.isConnecting },
      "onRetryConnect が保存済み会話の再開接続モックを起動する")
  }

  // MARK: - Helpers

  private func verifyFreshStatesAndConnectingPriority(
    body: HarnessTabBody, model: HarnessStreamModel
  ) {
    let gate = AsyncGate()
    defer { gate.release() }

    body.setPendingFirstInput("最初の依頼")
    body.binding = .fresh(failure: nil)
    XCTAssertEqual(model.screenMode, .statePanel(.freshDisconnected(pendingFirstInput: "最初の依頼")))

    body.binding = .fresh(failure: .adapterNotInstalled(nil))
    XCTAssertEqual(
      model.screenMode, .statePanel(.adapterMissing(kind: nil, pendingFirstInput: "最初の依頼")))

    body.binding = .fresh(failure: .adapterNotInstalled(.codex))
    XCTAssertEqual(
      model.screenMode, .statePanel(.adapterMissing(kind: .codex, pendingFirstInput: "最初の依頼")))

    let setupFailure = HarnessConnectFailure.from(
      HarnessAdapterError.corruptManagedAdapter(.claude, "broken"))
    guard case .adapterSetupRequired(let setupKind, let setupMessage) = setupFailure else {
      return XCTFail("corruptManagedAdapter は .adapterSetupRequired へ写像される")
    }
    XCTAssertEqual(setupKind, .claude)
    XCTAssertFalse(setupMessage.isEmpty)
    body.binding = .fresh(failure: setupFailure)
    XCTAssertEqual(
      model.screenMode,
      .statePanel(
        .adapterSetupRequired(
          kind: .claude, message: setupMessage, pendingFirstInput: "最初の依頼")))

    body.binding = .fresh(failure: .other("起動失敗"))
    XCTAssertEqual(
      model.screenMode,
      .statePanel(.connectFailed(message: "起動失敗", pendingFirstInput: "最初の依頼")))

    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(
      model.screenMode, .statePanel(.connecting(pendingFirstInput: "最初の依頼")),
      "isConnecting 中は残存 failure より接続中パネルを優先する")
    body.cancelResumeTask()
  }

  private func verifySavedStatesAndConnectingPriority(
    body: HarnessTabBody, model: HarnessStreamModel, convId: UUID
  ) {
    let gate = AsyncGate()
    defer { gate.release() }
    let stamp = Date(timeIntervalSince1970: 1_000)
    let saved = HarnessSavedConversation(
      id: convId.uuidString, cwd: TestScratch.caseDir.path,
      workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
      title: "保存済み会話", createdAt: stamp, updatedAt: stamp, closure: nil,
      approvalPolicy: .ask,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", agentSessionId: "a1", entries: [.message(text: "過去ログ")])
      ])

    body.applySavedConversation(saved, failure: nil)
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .neutral, isConnecting: false, message: .key(.harnessBannerSavedDisconnected),
          primaryAction: .reconnect, secondaryAction: nil)))
    XCTAssertEqual(model.displayedCommittedItems.count, 1, "未接続でも保存済みログを閲覧できる")
    XCTAssertEqual(model.approvalPolicy, .ask, ".saved 経路から保存済み承認ポリシーを投影する")

    body.applySavedConversation(saved, failure: .adapterNotInstalled(nil))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .key(.harnessBannerAdapterMissingAll),
          primaryAction: .configureAdapter(nil), secondaryAction: .retryConnect)))

    body.applySavedConversation(saved, failure: .adapterNotInstalled(.agy))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false,
          message: .formatString(.harnessBannerAdapterMissingKind, "agy"),
          primaryAction: .configureAdapter(.agy), secondaryAction: .retryConnect)))

    verifySavedAdapterSetupBanner(saved: saved, body: body, model: model)

    body.applySavedConversation(saved, failure: .other("再開エラー"))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .danger, isConnecting: false,
          message: .formatString(.harnessBannerResumeFailed, "再開エラー"),
          primaryAction: .retryConnect, secondaryAction: nil)))

    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .neutral, isConnecting: true, message: .key(.harnessBannerResuming),
          primaryAction: nil, secondaryAction: nil)),
      "saved でも isConnecting 中は失敗より再開中バナーを優先する")
    body.cancelResumeTask()
  }

  private func verifyLiveFailedAndUnavailableStates(
    body: HarnessTabBody, model: HarnessStreamModel, convId: UUID
  ) throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: convId.uuidString, cwd: TestScratch.caseDir.path, approvalPolicy: .never))
    }
    body.attachHub(hub)
    XCTAssertEqual(model.screenMode, .stream(banner: nil), ".live はバナーなしのストリーム画面")
    XCTAssertEqual(model.approvalPolicy, .never, ".live 経路から稼働中承認ポリシーを投影する")

    // .failed（スナップショットあり）と接頭辞二重付与抑止。
    hub.submitHuman("!crash 1")
    pumpMain(
      until: {
        if case .failed = body.binding { return true }
        return false
      },
      ".fatal 遷移")
    guard case .stream(let fatalBanner?) = model.screenMode else {
      return XCTFail("スナップショットありの .failed はバナー付きストリームになる")
    }
    XCTAssertEqual(fatalBanner.tone, .danger)
    XCTAssertEqual(fatalBanner.primaryAction, .reconnect)

    let fatalSnapshot = try XCTUnwrap(body.lastFatalSnapshot)
    XCTAssertEqual(fatalSnapshot.approvalPolicy, .never, "致命終了スナップショットが終了時点の承認ポリシーを採取する")
    XCTAssertEqual(model.approvalPolicy, .never, ".failed(snapshot) 経路から承認ポリシーを投影する")
    body.binding = .failed("ACP プロセスが異常終了しました。", snapshot: fatalSnapshot)
    guard case .stream(let prefixedBanner?) = model.screenMode else {
      return XCTFail("スナップショット付き .failed はストリームのまま")
    }
    XCTAssertEqual(prefixedBanner.message, .raw("ACP プロセスが異常終了しました。"))

    body.binding = .failed("exit 9", snapshot: fatalSnapshot)
    guard case .stream(let rawBanner?) = model.screenMode else {
      return XCTFail("スナップショット付き .failed はストリームのまま")
    }
    XCTAssertEqual(rawBanner.message, .formatString(.harnessBannerFatal, "exit 9"))

    // スナップショットなし .failed は中央エラーパネル。
    body.detachForClose()
    let freshBody = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .failed("crash"))
    defer { freshBody.detachForClose() }
    let freshModel = HarnessStreamModel(body: freshBody)
    freshBody.onChange = { [weak freshModel] change in
      MainActor.assumeIsolated { freshModel?.handleBodyChange(change) }
    }
    XCTAssertEqual(freshModel.screenMode, .statePanel(.fatal(reason: "crash")))

    // .unavailable 3 種すべてが中央パネルになりストリーム内容を持たない。
    for reason in [
      HarnessTabUnavailableReason.databaseUnavailable("lock"),
      .corruptConversation,
      .loadFailed("io error"),
    ] {
      freshBody.binding = .unavailable(reason)
      XCTAssertEqual(freshModel.screenMode, .statePanel(.unavailable(reason)))
      XCTAssertTrue(freshModel.displayedCommittedItems.isEmpty)
    }
  }

  private func verifySavedAdapterSetupBanner(
    saved: HarnessSavedConversation, body: HarnessTabBody, model: HarnessStreamModel
  ) {
    let nodeFailure = HarnessConnectFailure.from(HarnessAdapterError.missingNodeRuntime(.claude))
    let cmdFailure = HarnessConnectFailure.from(
      HarnessAdapterError.invalidCustomCommand(.codex, "syntax"))
    let unsafePathFailure = HarnessConnectFailure.from(
      HarnessAdapterError.unsafeManagedPath("/bad/link"))
    guard
      case .adapterSetupRequired(let nodeKind, let nodeMsg) = nodeFailure,
      case .adapterSetupRequired(let cmdKind, _) = cmdFailure,
      case .adapterSetupRequired(let unsafeKind, _) = unsafePathFailure
    else {
      return XCTFail("非未導入アダプタ解決エラーは .adapterSetupRequired へ写像される")
    }
    XCTAssertEqual(nodeKind, .claude)
    XCTAssertEqual(cmdKind, .codex)
    XCTAssertNil(unsafeKind)
    body.applySavedConversation(saved, failure: nodeFailure)
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .raw(nodeMsg),
          primaryAction: .configureAdapter(.claude), secondaryAction: .retryConnect)))

    // 解決経路で発生しない導入専用エラーや I/O 失敗は .adapterSetupRequired ではなく .other に留める。
    for nonSetup in [
      HarnessAdapterError.ioFailure("disk full"),
      HarnessAdapterError.missingNodeToolchain(missing: ["node", "npm"]),
    ] {
      if case .other = HarnessConnectFailure.from(nonSetup) {
      } else {
        XCTFail("非解決・回復不能エラーは .other に留める: \(nonSetup)")
      }
    }
  }
}

extension HarnessStreamStateAndMappingTests {
  /// `.adapterSetupRequired` の中央状態パネル（`.fresh`）と上部バナー（`.saved`）が日英双方で
  /// 「ACP アダプタを設定…」主操作＋「再試行」副操作・詳細文言を描画し、押下で各コールバックを発火する。
  func testAdapterSetupRequiredPanelAndBannerRenderLocalizedActionsAndInvokeCallbacks() throws {
    enableSwiftUIAccessibility()
    for lang in [Language.ja, .en] {
      let l10n = LocalizationStore(language: lang)
      let configureTitle = L10n.string(.harnessActionConfigureAdapter, lang)
      let retryTitle = L10n.string(.harnessActionRetry, lang)
      var openedKinds: [HarnessAgentKind?] = []
      var retryCount = 0
      let actions = HarnessStreamActions(
        onRetryConnect: { retryCount += 1 },
        onOpenAdapterSettings: { openedKinds.append($0) })

      let panelView = HarnessTabStateView(
        kind: .adapterSetupRequired(
          kind: .claude, message: "corrupt-detail", pendingFirstInput: "first-task"),
        actions: actions
      ).environment(\.localization, l10n)
      let panelWin = hostStreamView(panelView)
      let panelTexts = try accessibilityStaticTexts(in: panelWin)
      XCTAssertTrue(panelTexts.contains("corrupt-detail"), "\(lang): パネル失敗詳細が描画される")
      XCTAssertTrue(panelTexts.contains("first-task"), "\(lang): 初回入力プレビューが描画される")
      let panelNodes = try accessibilityNodes(in: panelWin)
      XCTAssertTrue(
        try XCTUnwrap(findButton(titled: configureTitle, in: panelNodes)).performPress())
      XCTAssertTrue(try XCTUnwrap(findButton(titled: retryTitle, in: panelNodes)).performPress())

      let bannerView = HarnessStreamBannerView(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .raw("node-missing"),
          primaryAction: .configureAdapter(.codex), secondaryAction: .retryConnect),
        actions: actions
      ).environment(\.localization, l10n)
      let bannerWin = hostStreamView(bannerView)
      let bannerTexts = try accessibilityStaticTexts(in: bannerWin)
      XCTAssertTrue(bannerTexts.contains("node-missing"), "\(lang): バナー失敗詳細が描画される")
      let bannerNodes = try accessibilityNodes(in: bannerWin)
      XCTAssertTrue(
        try XCTUnwrap(findButton(titled: configureTitle, in: bannerNodes)).performPress())
      XCTAssertTrue(try XCTUnwrap(findButton(titled: retryTitle, in: bannerNodes)).performPress())

      XCTAssertEqual(openedKinds, [.claude, .codex], "\(lang): 設定ボタンが対象 kind を渡す")
      XCTAssertEqual(retryCount, 2, "\(lang): パネル・バナー双方の再試行ボタンが発火する")
    }
  }

  private func hostStreamView<V: View>(_ view: V) -> NSWindow {
    let rect = NSRect(x: 0, y: 0, width: 640, height: 360)
    let window = NSWindow(
      contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: view.frame(width: rect.width, height: rect.height))
    host.frame = rect
    window.contentView = host
    _ = holdUntilTestEnds(window)
    return window
  }
}
