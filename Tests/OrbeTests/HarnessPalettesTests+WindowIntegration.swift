import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` + `AppShellModel.Overlay` 上での `model` / `sessions` ポップオーバー統合——
/// 現在の親は親接続のライブ候補だけを出す表示契約、`.saved` での可否、モーダル保護、
/// タブ／workspace／エディター遷移時の `dismissHarnessPalettesIfDetached()` 自動閉鎖、
/// 非ライブ化時のライブ同期閉鎖、および閉鎖後の次 tick フォーカス返却を守る。
extension HarnessPalettesTests {
  /// 親ライブ候補未取得時の候補なし表示・タブ/workspace/エディター離脱時の自動閉鎖・
  /// モーダル保護・非ライブ化自動閉鎖・閉鎖後次 tick フォーカス返却を実 `WindowController` で検証する。
  func testWindowControllerPalettesLiveChoiceOnlyDetachedDismissLiveSyncAndNextTickFocus() throws {
    let dirA = TestScratch.caseDir.appendingPathComponent("ws-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "wsA", rootPath: dirA.path, activeTab: 0, tabs: [.terminal(cwd: dirA.path)]),
        WorkspaceState(
          name: "wsB", rootPath: dirB.path, activeTab: 0, tabs: [.terminal(cwd: dirB.path)]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. レジストリに別会話のキャッシュがあっても、親接続の候補が空なら候補なしとして表示する。
    wc.harnessHubRegistry.updateModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-opus",
        options: [HarnessACPSelectOption(value: "cached-opus", name: "Cached Opus")]))

    let script = try HarnessTestSupport.makePythonScript(
      named: "u9_empty_config_options.py", body: Self.emptyConfigOptionsPython)
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dirA.path, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.cancelResumeTask()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dirA.path,
          workspaceId: wc.current.id, workspaceRootPath: dirA.path,
          launcher: { _ in HarnessAdapterCommand(executable: script) },
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout)
    XCTAssertNil(hub.modelChoice(forSession: "s1"), "前提: 親接続にはモデル候補が無い")

    try verifyLiveChoiceOnlyCandidates(wc: wc, tab: tab)
    try verifyDetachedAutoDismissAndModalGuard(wc: wc, window: window, tab: tab, stream: stream)
    try verifySavedTabPalettesAndNonLiveAutoDismiss(
      wc: wc, window: window, tab: tab, body: body, dir: dirA.path)
  }

  // MARK: - Helpers

  private func verifyLiveChoiceOnlyCandidates(wc: WindowController, tab: WorkspaceTab) throws {
    wc.showHarnessModelPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    let modelPalette = try XCTUnwrap(wc.model.harnessModelPalette)
    let claudeRows = modelPalette.content.rows.filter { $0.kind == .claude }
    XCTAssertEqual(
      claudeRows.map(\.id), ["claude/empty"],
      "親ライブ候補が未取得なら別会話キャッシュを候補に流用せず候補なしを案内する")
    XCTAssertFalse(claudeRows[0].isEnabled)
    XCTAssertFalse(modelPalette.content.rows.contains { $0.label.contains("cached-opus") })
  }

  private func verifyDetachedAutoDismissAndModalGuard(
    wc: WindowController,
    window: OrbeWindowFake,
    tab: WorkspaceTab,
    stream: HarnessStreamModel
  ) throws {
    // 1. タブ切替で自動閉鎖。
    wc.select(.tab(wc.current.tabs[0]))
    XCTAssertEqual(wc.model.overlay, .none, "別タブ切替で model ポップオーバーが自動閉鎖される")
    XCTAssertNil(wc.model.harnessModelPalette)

    // 2. エディター面遷移（presentation 変化）で自動閉鎖。
    wc.select(.tab(tab))
    wc.showHarnessSessionsPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessSessionsPalette)
    wc.toggleEditorFace()
    XCTAssertEqual(wc.model.overlay, .none, "エディター面遷移で sessions ポップオーバーが自動閉鎖される")
    XCTAssertNil(wc.model.harnessSessionsPalette)
    wc.toggleEditorFace()

    // 3. workspace 切替で自動閉鎖。
    wc.showHarnessModelPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    wc.switchWorkspace(to: 1)
    XCTAssertEqual(wc.model.overlay, .none, "別 workspace 切替で自動閉鎖される")
    wc.switchWorkspace(to: 0)

    // 4. ポップオーバー表示で入力欄から検索欄へ焦点が移り、閉鎖後の次 tick で入力欄へ復帰する。
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    wc.focusSelection()
    flush(window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === composer, "前提: ポップオーバー表示前はハーネス入力欄に焦点がある")
    wc.showHarnessModelPalette(for: tab)
    flush(window)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let field = window.firstResponder as? NSTextView else { return false }
        return field !== composer
      },
      timeout: Support.timeout, "model ポップオーバー表示で検索欄へ焦点が移る")
    wc.dismissPalette()
    flush(window)
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(
      window.firstResponder === composer,
      "ポップオーバー閉鎖後の次 tick でハーネス入力欄へフォーカスが返る")

    // 5. 真のモーダル表示中はどちらも開けない。
    wc.model.overlay = .languageSelect
    wc.showHarnessModelPalette(for: tab)
    wc.showHarnessSessionsPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .languageSelect)
    wc.model.overlay = .none
  }

  private func verifySavedTabPalettesAndNonLiveAutoDismiss(
    wc: WindowController,
    window: OrbeWindowFake,
    tab: WorkspaceTab,
    body: HarnessTabBody,
    dir: String
  ) throws {
    // 1. model ポップオーバー表示中に対象タブが非ライブ化（.failed）するとライブ同期で自動閉鎖する。
    wc.showHarnessModelPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    body.binding = .failed("process exited")
    XCTAssertEqual(wc.model.overlay, .none, "非ライブ化で model ポップオーバーが自動閉鎖される")
    XCTAssertNil(wc.model.harnessModelPalette)

    // 2. .saved（過去ログ閲覧）では sessions は開けるが model は開けない。
    let stamp = Date(timeIntervalSince1970: 1_000)
    body.applySavedConversation(
      HarnessSavedConversation(
        id: body.conversationId.uuidString, cwd: dir, workspaceId: wc.current.id,
        workspaceRootPath: dir, title: "過去会話", createdAt: stamp, updatedAt: stamp, closure: nil,
        sessions: [
          HarnessSavedSession(
            id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
            model: "m1", agentSessionId: "a1", entries: []),
          HarnessSavedSession(
            id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "plan", roleSource: .user,
            model: "m2", agentSessionId: "a2", entries: []),
        ]))
    flush(window)

    wc.showHarnessModelPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .none, "非ライブの過去ログ閲覧では model ポップオーバーを開かない")

    wc.showHarnessSessionsPalette(for: tab)
    XCTAssertEqual(wc.model.overlay, .harnessSessionsPalette, "過去ログ閲覧でも sessions ポップオーバーは開く")
    let sp = try XCTUnwrap(wc.model.harnessSessionsPalette)
    sp.tap("s2")
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(body.hostView.streamModel?.activeDisplayedSessionId, "s2")
  }

  private static let emptyConfigOptionsPython = """
    import json, sys
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
          "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
      elif m == "session/new":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s-empty",
          "configOptions":[\(HarnessTestSupport.defaultModeConfigOptionPython)]}}), flush=True)
      elif m == "session/prompt":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
    """
}
