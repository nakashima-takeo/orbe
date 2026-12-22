import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスタブの全 6 結合状態（`.dormant`/`.fresh`/`.saved`/`.live`/`.failed`/`.unavailable`）の画面写像、
/// `WindowController` のアクション結線、`HarnessGroupTracker.GroupSnapshot`、および
/// `HarnessStreamEntryMapper` 全 25 確定種＋3 進行中種の網羅写像・境界規則を守る。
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

  /// 全 6 結合状態・`isConnecting` 優先・`.fresh` のドラフト／初回失敗バナー・`.failed` スナップショット有無・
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

    body.binding = .fresh()
    XCTAssertEqual(model.screenMode, .draft(banner: nil), "失敗のない .fresh は 0 ターン目ドラフト")

    body.binding = .fresh(failure: .adapterNotInstalled(nil))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: freshFailureBanner(
          tone: .warning, message: .adapterError(.noAdapterInstalled),
          primary: .configureAdapter(nil), secondary: .retryFreshSubmit)))

    body.binding = .fresh(failure: .adapterNotInstalled(.codex))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: freshFailureBanner(
          tone: .warning, message: .adapterError(.adapterNotInstalled(.codex)),
          primary: .configureAdapter(.codex), secondary: .retryFreshSubmit)))

    let setupError = HarnessAdapterError.corruptManagedAdapter(.claude, "broken")
    let setupFailure = HarnessConnectFailure.from(setupError)
    XCTAssertEqual(setupFailure, .adapterSetupRequired(setupError), "診断エラーを構造のまま保持する")
    XCTAssertEqual(setupFailure.focusKind, .claude)
    body.binding = .fresh(failure: setupFailure)
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: freshFailureBanner(
          tone: .warning, message: .adapterError(setupError),
          primary: .configureAdapter(.claude), secondary: .retryFreshSubmit)))

    body.binding = .fresh(failure: .other("起動失敗"))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: freshFailureBanner(
          tone: .danger, message: .formatString(.harnessBannerFreshConnectFailed, "起動失敗"),
          primary: .retryFreshSubmit, secondary: .openModelPalette)))

    body.beginConnectTask(pendingFirstInput: .composer("最初の依頼")) { _ in
      Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(
      model.screenMode, .stream(banner: nil), "接続中は残存 failure より接続中（バナーなし）を優先する")
    XCTAssertEqual(
      model.displayedItems.last?.id, HarnessStreamModel.freshPendingInputItemId,
      "接続中は送った初回入力を仮の発話カードで示す")
    body.cancelResumeTask()
    XCTAssertNil(body.pendingFirstInput, "終了・閉鎖用の取消は未送信入力を残さない")
  }

  private func freshFailureBanner(
    tone: HarnessStreamBanner.Tone,
    message: HarnessDisplayText,
    primary: HarnessStreamBanner.Action,
    secondary: HarnessStreamBanner.Action
  ) -> HarnessStreamBanner {
    HarnessStreamBanner(
      tone: tone, isConnecting: false, message: message, primaryAction: primary,
      secondaryActions: [secondary], dismissAction: .returnToDraft)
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
          primaryAction: .reconnect, secondaryActions: [])))
    XCTAssertEqual(model.displayedItems.count, 1, "未接続でも保存済みログを閲覧できる")
    XCTAssertEqual(model.approvalPolicy, .ask, ".saved 経路から保存済み承認ポリシーを投影する")

    body.applySavedConversation(saved, failure: .adapterNotInstalled(nil))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .key(.harnessBannerAdapterMissingAll),
          primaryAction: .configureAdapter(nil), secondaryActions: [.retryConnect])))

    body.applySavedConversation(saved, failure: .adapterNotInstalled(.agy))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false,
          message: .formatString(.harnessBannerAdapterMissingKind, "agy"),
          primaryAction: .configureAdapter(.agy), secondaryActions: [.retryConnect])))

    verifySavedAdapterSetupBanner(saved: saved, body: body, model: model)

    body.applySavedConversation(saved, failure: .other("再開エラー"))
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .danger, isConnecting: false,
          message: .formatString(.harnessBannerResumeFailed, "再開エラー"),
          primaryAction: .retryConnect, secondaryActions: [])))

    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .neutral, isConnecting: true, message: .key(.harnessBannerResuming),
          primaryAction: nil, secondaryActions: [])),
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
      XCTAssertTrue(freshModel.displayedItems.isEmpty)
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
    XCTAssertEqual(nodeFailure, .adapterSetupRequired(.missingNodeRuntime(.claude)))
    XCTAssertEqual(cmdFailure, .adapterSetupRequired(.invalidCustomCommand(.codex, "syntax")))
    XCTAssertEqual(unsafePathFailure, .adapterSetupRequired(.unsafeManagedPath("/bad/link")))
    XCTAssertEqual(nodeFailure.focusKind, .claude)
    XCTAssertEqual(cmdFailure.focusKind, .codex)
    XCTAssertNil(unsafePathFailure.focusKind, "共通パス異常は特定 CLI へ遷移しない")
    body.applySavedConversation(saved, failure: nodeFailure)
    XCTAssertEqual(
      model.screenMode,
      .stream(
        banner: HarnessStreamBanner(
          tone: .warning, isConnecting: false, message: .adapterError(.missingNodeRuntime(.claude)),
          primaryAction: .configureAdapter(.claude), secondaryActions: [.retryConnect])))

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
