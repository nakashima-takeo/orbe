import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブの一方向所有・閉鎖時 `deinit` 解放、`HarnessTabBody` の複合変更バッチ通知と
/// `attachHub` 順序保証、`.fatal` 直前スナップショット確保と解放、確定／進行中キャッシュ分離を守る。
///
/// 壊れると何が起きるか。タブ閉鎖後も `WorkspaceTab` や `HarnessStreamModel` が強参照循環でリークし
/// `tab_closed` 制御イベントが消失する。`attachHub` の初回入力が `.bodyChanged` より先に走って
/// 履歴反映を取りこぼす。親プロセス予期せぬ終了で直前のログが画面から消える。ストリーミング出力が
/// 確定 Markdown キャッシュを追い出して毎チャンク全履歴を再パースさせる。
@MainActor
final class HarnessStreamLifecycleTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// `WindowController.wireHarnessBody` で実ストリーム UI を結線したハーネスタブを閉じると、
  /// 5 フックが解除され、所有チェーン全体が循環せず `deinit` 解放されて `tab_closed` が届く。
  func testWiredHarnessTabCloseDeinitializesOwnershipChainAndEmitsTabClosed() throws {
    let (wc, window) = try makeWindowControllerWithTerminalTab()
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }

    weak var weakTab: WorkspaceTab?
    weak var weakBody: HarnessTabBody?
    weak var weakHost: HarnessTabHostView?
    weak var weakModel: HarnessStreamModel?

    let closedTabId: Int = try autoreleasepool {
      let opened = try XCTUnwrap(
        wc.openHarnessTab(workspaceIndex: 0, cwd: TestScratch.caseDir.path, selects: true))
      let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
      let body = try XCTUnwrap(tab.harnessBody)
      let host = body.hostView
      let model = try XCTUnwrap(host.streamModel)
      XCTAssertNotNil(body.onChange, "前提: wireHarnessBody が onChange を結線している")
      XCTAssertNotNil(body.onFocusInquiry, "前提: wireHarnessBody が onFocusInquiry を結線している")
      XCTAssertNotNil(host.onHarnessKeyEquivalent)
      XCTAssertNotNil(host.onHarnessKeyDown)
      XCTAssertNotNil(host.onHarnessFaceAction)

      weakTab = tab
      weakBody = body
      weakHost = host
      weakModel = model

      armTabClosed(wire: wire, tabId: opened.tabId)
      wc.closeTab(tab, origin: .controlAPI)
      assertHooksCleared(body: body, host: host)
      return opened.tabId
    }

    flush(window)
    nextTurn()

    XCTAssertNil(weakTab, "WorkspaceTab が強参照循環せず解放される")
    XCTAssertNil(weakBody, "HarnessTabBody が強参照循環せず解放される")
    XCTAssertNil(weakHost, "HarnessTabHostView が強参照循環せず解放される")
    XCTAssertNil(weakModel, "HarnessStreamModel が強参照循環せず解放される")
    let event = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(event["tabId"] as? Int, closedTabId, "deinit 由来の tab_closed イベントが届く")
  }

  /// `HarnessTabBody` は複合遷移を 1 回の `.bodyChanged` へ集約し、`attachHub` では
  /// `.bodyChanged` 確定後に `pendingFirstInput` を送信して `.hubEvent` が後続する順序を保つ。
  func testTabBodyBatchesCompoundChangesAndEmitsBodyChangedBeforePendingFirstInput() throws {
    let convId = UUID()
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: convId.uuidString))
    }

    let body = HarnessTabBody(
      conversationId: convId, cwd: "/repo/old", hostView: HarnessTabHostView(), binding: .dormant)
    defer { body.detachForClose() }

    let recorder = BodyChangeRecorder()
    body.onChange = { [unowned body] change in
      recorder.record(change, body: body)
    }

    verifyConnectAndSavedBatching(body: body, convId: convId, recorder: recorder)

    // hub にタイトルを事前確定させ、submitHuman 由来の .titleChanged を分離して attachHub の集約回数を測る。
    hub.updateTitle("既存タイトル")
    body.setPendingFirstInput(.composer("!say ordered-first-input"))
    recorder.events.removeAll()
    body.attachHub(hub)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let bodyChangedCount = recorder.events.count {
      if case .bodyChanged = $0 { return true }
      return false
    }
    XCTAssertEqual(bodyChangedCount, 1, "attachHub の .bodyChanged は 1 回だけ")
    XCTAssertEqual(
      recorder.events.first, .bodyChanged(isLive: true, pendingInput: nil),
      ".bodyChanged 時点で live 確定かつ pendingFirstInput 消費済み")
    XCTAssertTrue(
      recorder.events.dropFirst().contains(.entriesAppended),
      "pendingFirstInput の自動送信に伴う .entriesAppended は .bodyChanged の後に届く")

    recorder.events.removeAll()
    body.syncConversationTitle("タイトル更新")
    XCTAssertTrue(recorder.events.isEmpty, "conversationTitle 変更だけでは .bodyChanged を発火しない")

    recorder.events.removeAll()
    body.detachForClose()
    XCTAssertTrue(recorder.events.isEmpty, "detachForClose は先頭で onChange を解除するため通知しない")
    XCTAssertNil(body.onChange)
  }

  // MARK: - Helpers

  private enum BodyChangeRecord: Equatable {
    case bodyChanged(isLive: Bool, pendingInput: String?)
    case entriesAppended
    case otherHubEvent
  }

  private final class BodyChangeRecorder {
    var events: [BodyChangeRecord] = []

    func record(_ change: HarnessTabBody.Change, body: HarnessTabBody) {
      switch change {
      case .bodyChanged:
        let isLive: Bool
        if case .live = body.binding { isLive = true } else { isLive = false }
        events.append(.bodyChanged(isLive: isLive, pendingInput: body.pendingFirstInput?.text))
      case .hubEvent(.entriesAppended):
        events.append(.entriesAppended)
      case .hubEvent:
        events.append(.otherHubEvent)
      }
    }
  }

  private func verifyConnectAndSavedBatching(
    body: HarnessTabBody, convId: UUID, recorder: BodyChangeRecorder
  ) {
    let gate = AsyncGate()
    defer { gate.release() }
    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(recorder.events.count, 1, "beginConnectTask は .bodyChanged を 1 回だけ通知する")

    recorder.events.removeAll()
    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(recorder.events.count, 1, "接続中の世代交代（取消＋再開始）も .bodyChanged 1 回へ集約する")
    XCTAssertTrue(body.isConnecting)

    recorder.events.removeAll()
    body.cancelResumeTask()
    XCTAssertEqual(recorder.events.count, 1, "cancelResumeTask は .bodyChanged を 1 回だけ通知する")

    recorder.events.removeAll()
    body.applySavedConversation(makeMinimalSavedConversation(id: convId, cwd: "/repo/new"))
    XCTAssertEqual(recorder.events.count, 1, "applySavedConversation は複数プロパティ更新を 1 回へ集約する")
  }

  private func makeWindowControllerWithTerminalTab() throws -> (WindowController, OrbeWindowFake) {
    let dir = TestScratch.caseDir.path
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    return (WindowController(window: window), window)
  }

  private func armTabClosed(wire: ControlWire, tabId: Int) {
    wire.send([
      "jsonrpc": "2.0", "id": 1, "method": "wait_for_event",
      "params": ["kinds": ["tab_closed"], "tabId": tabId],
    ])
    wire.barrier()
  }

  private func assertHooksCleared(body: HarnessTabBody, host: HarnessTabHostView) {
    XCTAssertNil(body.onChange, "閉鎖時に onChange が解除される")
    XCTAssertNil(body.onFocusInquiry, "閉鎖時に onFocusInquiry が解除される")
    XCTAssertNil(host.onHarnessKeyEquivalent, "閉鎖時にキー等価フックが解除される")
    XCTAssertNil(host.onHarnessKeyDown, "閉鎖時に局所キーフックが解除される")
    XCTAssertNil(host.onHarnessFaceAction, "閉鎖時に面ローカル操作フックが解除される")
  }

  func makeMinimalSavedConversation(id: UUID, cwd: String) -> HarnessSavedConversation {
    let stamp = Date(timeIntervalSince1970: 1_000)
    return HarnessSavedConversation(
      id: id.uuidString, cwd: cwd, workspaceId: Support.defaultWorkspaceId,
      workspaceRootPath: cwd, title: "過去会話", createdAt: stamp, updatedAt: stamp, closure: nil,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "fake-small", agentSessionId: "a1", entries: [.message(text: "saved")])
      ])
  }
}
