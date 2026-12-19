import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 独立 4 番目エージェント `harness` の GUI 起動導線（`availableGUIAgents`・`⌘⇧C` の 0 ターン目ドラフト・
/// タブ追加メニュー・`firstInput` 自動送信／失敗時の入力欄復元／`retryHarnessConnect` 再送信・背景即時起動）、
/// `connectTaskToken` 世代保護、およびタブ右クリック「エージェント状態をリセット」の無効化を守る。
///
/// 壊れると何が起きるか。`default-agent = "harness"` で `⌘⇧C` やタブ追加メニューが起動できない。
/// `⌘⇧X` から渡した Issue/PR の最初の入力がアダプタ未導入や背景起動で消える。
/// キャンセル済み接続タスクの遅着結果で新しい接続状態が上書きされる。
/// ハーネスタブで端末専用の「状態をリセット」が有効に見えたり状態を壊したりする。
@MainActor
final class HarnessLaunchAndFirstInputTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  func fakeACPCommand() -> String {
    "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
  }

  func restoreWorkspaces(
    _ workspaces: [WorkspaceState],
    active: Int = 0,
    global: SettingsLayer = SettingsLayer()
  ) throws -> WindowController {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
  }

  /// `availableGUIAgents` の並び（`claude > codex > agy > harness`・既存 3 CLI 非波及）、
  /// `default-agent = "harness"` による `⌘⇧C` 起動・タブ追加メニュー先頭・`firstInput` 自動送信を検証する。
  func testGUILaunchEntryPointsOrderAndFirstInputAutoSendOnConnect() throws {
    XCTAssertEqual(AgentCatalog.profiles.map(\.command), ["claude", "codex", "agy"])

    var global = SettingsLayer()
    global[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    global[SettingKeys.agentCommandClaude] = "claude"
    global[SettingKeys.agentCommandCodex] = "codex --no-daemon"
    global[SettingKeys.agentCommandAgy] = "agy --dangerously-skip-permissions"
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

    // 1. GUI 起動候補の順序は claude > codex > agy > harness。
    XCTAssertEqual(
      wc.availableGUIAgents(in: wc.current).map(\.command),
      ["claude", "codex", "agy", "harness"])

    // 2. タブ追加メニューの先頭は既定の harness。
    wc.showTabAddMenu()
    XCTAssertEqual(wc.model.tabAddMenu?.rows.first, .agent(.harness))
    wc.dismissPalette()

    // 3. ⌘⇧C でハーネスタブが外部プロセスを起動せず 0 ターン目ドラフトで開く。
    let tabsBefore = wc.current.tabs.count
    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.current.tabs.count, tabsBefore + 1)
    let launchedTab = try XCTUnwrap(wc.current.tabs.last)
    let launchedBody = try XCTUnwrap(launchedTab.harnessBody)
    nextTurn()
    XCTAssertEqual(launchedBody.hostView.streamModel?.screenMode, .draft(banner: nil))
    XCTAssertFalse(launchedBody.isConnecting, "初回入力なしの起動は接続しない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")

    // 4. firstInput 付き起動で接続確立時に hub.submitHuman へ自動送信される。
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say hello-first-input"))
    let inputTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(inputTab.harnessBody)
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "firstInput が自動送信され親ターンが完了")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("hello-first-input"))
    XCTAssertNil(body.pendingFirstInput, "送信後は pendingFirstInput を消費済み")
  }

  /// アダプタ未導入時に `firstInput` が破棄されず入力欄へ戻り、`retryHarnessConnect` 成功時に送信されること、
  /// および背景 WS への新規起動が即起床・接続・`firstInput` 送信を開始し、後続選択で二重起動しないことを検証する。
  func testFirstInputHeldAcrossAdapterNotInstalledAndSentOnRetryAndBackgroundSelect() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "bg", rootPath: dirB.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 全種未導入は接続中を経由せず同期で失敗し、firstInput を入力欄へ戻す。
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say retry-input"))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil), "全種アダプタ未導入エラー着地")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.pendingFirstInput, "失敗した初回入力はタブ本体に残さない")
    let stream = try XCTUnwrap(body.hostView.streamModel)
    XCTAssertEqual(stream.composer.draft, "!say retry-input", "失敗時は firstInput を入力欄へ戻す")
    XCTAssertTrue(stream.isFreshFailure)

    // 2. アダプタ設定後に retryHarnessConnect → 接続成功して保持済み firstInput が送信される。
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertFalse(body.isConnecting, "前提: 手動 retryHarnessConnect 前に自動再接続が走っていない")
    wc.retryHarnessConnect(for: tab)
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "retryHarnessConnect 成功と firstInput 送信")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("retry-input"))
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(stream.composer.draft, "", "再試行で送り直した入力は入力欄から消える")

    // 3. 背景 WS への新規起動は選択を待たずに即起床・接続・firstInput 送信し、後続選択でも同一ハブを維持する。
    let bgOpened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: "!say bg-immediate"))
    let bgTab = try XCTUnwrap(wc.controlResolveTab(bgOpened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)
    XCTAssertTrue(bgTab.activated, "背景 WS へのハーネス新規起動は即座に activated になる")
    XCTAssertEqual(wc.workspaces[1].dormantAgentCount(), 0, "新規起動タブは休眠計上に含めない")
    pumpMain(
      until: {
        guard case .live(let bgHub) = bgBody.binding else { return false }
        return Support.outcomeCount(in: bgHub) >= 1
      },
      "背景 WS の新規起動が即接続され firstInput が送信される")
    guard case .live(let bgHub) = bgBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: bgHub, sessionId: "s1").contains("bg-immediate"))
    XCTAssertNil(bgBody.pendingFirstInput)

    wc.switchWorkspace(to: 1)
    nextTurn()
    guard case .live(let afterSelectHub) = bgBody.binding else {
      return XCTFail("選択後も .live が維持されるべき")
    }
    XCTAssertTrue(afterSelectHub === bgHub, "後続選択で二重起動・ハブ差し替えを起こさない")
  }

  /// `connectTaskToken` 世代保護により、キャンセル済み旧接続タスクが遅着終了しても
  /// 新世代の `isConnecting` や接続結果を上書きしない。
  func testConnectTaskTokenPreventsStaleTaskFromClearingNewerGeneration() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: repo.root, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }

    let staleGate = AsyncGate()
    let freshGate = AsyncGate()
    defer {
      staleGate.release()
      freshGate.release()
    }
    var staleFinished = false

    body.beginConnectTask { token in
      Task { @MainActor in
        defer {
          body.finishConnectTask(token: token)
          staleFinished = true
        }
        _ = await staleGate.wait(resumeOnCancel: false)
      }
    }
    pumpMain(until: { staleGate.hasEntered }, "旧タスク開始")
    XCTAssertTrue(body.isConnecting)

    // 新世代の接続タスクへ切り替えると旧タスクはキャンセルされる。
    body.beginConnectTask { token in
      Task { @MainActor in
        defer { body.finishConnectTask(token: token) }
        _ = await freshGate.wait(resumeOnCancel: false)
      }
    }
    pumpMain(until: { freshGate.hasEntered }, "新タスク開始")

    // 旧タスクが遅着して defer の finishConnectTask(oldToken) を実行しても新世代の isConnecting は保たれる。
    staleGate.release()
    pumpMain(until: { staleFinished }, "旧タスク遅着完了")
    XCTAssertTrue(body.isConnecting, "旧世代の defer が新世代の resumeTask を消してはならない")

    freshGate.release()
    pumpMain(until: { !body.isConnecting }, "新タスク完了で isConnecting == false")
  }

  /// ハーネスタブでは状態グリフがあってもタブ右クリック「エージェント状態をリセット」が無効化され、
  /// `resetAgentState()` も状態を変更しない。
  func testHarnessTabDisablesResetAgentStateInTabStripAndNoOpsReset() throws {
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

    let termTab = try XCTUnwrap(wc.current.tabs.first)
    wc.controlReportAgent(
      tab: termTab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "t1"))

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!permission reset-check"))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    pumpMain(until: { harnessTab.agentState == "waiting" }, "ハーネス waiting 到達")
    wc.flushChrome()

    let strip = wc.tabStrip(of: wc.current)
    let termCell = try XCTUnwrap(strip.cells.first { $0.tabId == termTab.id })
    let harnessCell = try XCTUnwrap(strip.cells.first { $0.tabId == harnessTab.id })
    XCTAssertNotNil(termCell.glyph)
    XCTAssertTrue(termCell.canResetAgentState, "端末タブ（グリフあり）はリセット可能")
    XCTAssertEqual(harnessCell.glyph, .waiting)
    XCTAssertFalse(harnessCell.canResetAgentState, "ハーネスタブはグリフありでもリセット無効")

    harnessTab.resetAgentState()
    XCTAssertEqual(harnessTab.agentState, "waiting", "ハーネスタブへの resetAgentState は no-op")
  }

  /// 背景 WS への初回入力なし起動は即起床してもドラフト待機（接続しない）に留まり、初回入力付き起動は即接続されて
  /// 後続の選択と `.live` に対する `retryHarnessConnect` のいずれでも二重起動やハブ破壊が起きないことを検証する。
  func testBackgroundFreshLaunchStartsImmediatelyAndIgnoresRetryOnLiveAndLaterSelect() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-bg-live", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "bg", rootPath: dirB.path, activeTab: 0, tabs: []),
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let draftOpened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: nil))
    let draftTab = try XCTUnwrap(wc.controlResolveTab(draftOpened.tabId))
    XCTAssertTrue(draftTab.activated, "背景 WS の初回入力なし起動も即座に activated になる")
    nextTurn()
    XCTAssertEqual(draftTab.harnessBody?.draftConfig?.kind, .claude, "背景でもドラフト待機（接続しない）")
    XCTAssertEqual(draftTab.harnessBody?.isConnecting, false)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "初回入力なしの背景起動は ACP プロセスを起動しない")

    let bgOpened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: "!say bg-live"))
    let bgTab = try XCTUnwrap(wc.controlResolveTab(bgOpened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)
    XCTAssertTrue(bgTab.activated, "背景 WS 新規起動は即座に activated になる")
    pumpMain(
      until: {
        if case .live = bgBody.binding { return true }
        return false
      },
      "背景タブが新規起動直後に .live に到達")
    guard case .live(let initialHub) = bgBody.binding else { return XCTFail(".live でない") }

    // .live 状態に対する retryHarnessConnect は no-op でハブを壊さない。
    wc.retryHarnessConnect(for: bgTab)
    nextTurn()
    XCTAssertFalse(bgBody.isConnecting)
    guard case .live(let afterRetryHub) = bgBody.binding else {
      return XCTFail("retryHarnessConnect 後も .live が維持されるべきだが \(bgBody.binding) に遷移した")
    }
    XCTAssertTrue(afterRetryHub === initialHub)

    // 後から背景 WS へ切り替えてタブを選択しても二重起動せず同一 .live ハブが維持される。
    wc.switchWorkspace(to: 1)
    nextTurn()
    XCTAssertFalse(bgBody.isConnecting)
    guard case .live(let afterSelectHub) = bgBody.binding else {
      return XCTFail("選択後も .live が維持されるべきだが \(bgBody.binding) に遷移した")
    }
    XCTAssertTrue(afterSelectHub === initialHub)
  }
}
