import AppKit
import Foundation
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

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
      wc.session.finalizeHarnessForTermination()
    }

    XCTAssertEqual(
      wc.session.availableGUIAgents(in: wc.current).map(\.command),
      ["claude", "codex", "agy", "harness"])

    wc.showTabAddMenu()
    XCTAssertEqual(wc.model.tabAddMenu?.rows.first, .agent(.harness))
    wc.dismissPalette()

    let tabsBefore = wc.current.tabs.count
    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.current.tabs.count, tabsBefore + 1)
    let launchedTab = try XCTUnwrap(wc.current.tabs.last)
    let launchedBody = try XCTUnwrap(launchedTab.harnessBody)
    nextTurn()
    XCTAssertEqual(wc.harnessHost(of: launchedBody)?.streamModel?.screenMode, .draft(banner: nil))
    XCTAssertFalse(launchedBody.isConnecting, "初回入力なしの起動は接続しない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say hello-first-input"))
    let inputTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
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

  func testFirstInputHeldAcrossAdapterNotInstalledAndSentOnRetryAndBackgroundSelect() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "bg", rootPath: dirB.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say retry-input")
    )
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil), "全種アダプタ未導入エラー着地")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.pendingFirstInput, "失敗した初回入力はタブ本体に残さない")
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(stream.composer.draft, "!say retry-input", "失敗時は firstInput を入力欄へ戻す")
    XCTAssertTrue(stream.isFreshFailure)

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertFalse(body.isConnecting, "前提: 手動の再試行の前に自動再接続が走っていない")
    stream.retryFreshInput()
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "再試行の成功と firstInput 送信")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("retry-input"))
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertEqual(stream.composer.draft, "", "再試行で送り直した入力は入力欄から消える")

    let bgOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 1, cwd: dirB.path, firstInput: "!say bg-immediate"))
    let bgTab = try XCTUnwrap(wc.session.controlResolveTab(bgOpened.tabId))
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

    wc.session.switchWorkspace(to: 1)
    nextTurn()
    guard case .live(let afterSelectHub) = bgBody.binding else {
      return XCTFail("選択後も .live が維持されるべき")
    }
    XCTAssertTrue(afterSelectHub === bgHub, "後続選択で二重起動・ハブ差し替えを起こさない")
  }

  func testConnectTaskTokenPreventsStaleTaskFromClearingNewerGeneration() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: repo.root, binding: .fresh())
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

    body.beginConnectTask { token in
      Task { @MainActor in
        defer { body.finishConnectTask(token: token) }
        _ = await freshGate.wait(resumeOnCancel: false)
      }
    }
    pumpMain(until: { freshGate.hasEntered }, "新タスク開始")

    staleGate.release()
    pumpMain(until: { staleFinished }, "旧タスク遅着完了")
    XCTAssertTrue(body.isConnecting, "旧世代の defer が新世代の resumeTask を消してはならない")

    freshGate.release()
    pumpMain(until: { !body.isConnecting }, "新タスク完了で isConnecting == false")
  }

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
      wc.session.finalizeHarnessForTermination()
    }

    let termTab = try XCTUnwrap(wc.current.tabs.first)
    wc.deliverReport(
      tab: termTab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "t1"))

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!permission reset-check"))
    let harnessTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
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
      wc.session.finalizeHarnessForTermination()
    }

    let draftOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: nil))
    let draftTab = try XCTUnwrap(wc.session.controlResolveTab(draftOpened.tabId))
    XCTAssertTrue(draftTab.activated, "背景 WS の初回入力なし起動も即座に activated になる")
    nextTurn()
    XCTAssertEqual(draftTab.harnessBody?.draftConfig?.kind, .claude, "背景でもドラフト待機（接続しない）")
    XCTAssertEqual(draftTab.harnessBody?.isConnecting, false)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "初回入力なしの背景起動は ACP プロセスを起動しない")

    let bgOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: "!say bg-live"))
    let bgTab = try XCTUnwrap(wc.session.controlResolveTab(bgOpened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)
    XCTAssertTrue(bgTab.activated, "背景 WS 新規起動は即座に activated になる")
    pumpMain(
      until: {
        if case .live = bgBody.binding { return true }
        return false
      },
      "背景タブが新規起動直後に .live に到達")
    guard case .live(let initialHub) = bgBody.binding else { return XCTFail(".live でない") }

    wc.session.retryHarnessConnect(for: bgTab)
    nextTurn()
    XCTAssertFalse(bgBody.isConnecting)
    guard case .live(let afterRetryHub) = bgBody.binding else {
      return XCTFail("retryHarnessConnect 後も .live が維持されるべきだが \(bgBody.binding) に遷移した")
    }
    XCTAssertTrue(afterRetryHub === initialHub)

    wc.session.switchWorkspace(to: 1)
    nextTurn()
    XCTAssertFalse(bgBody.isConnecting)
    guard case .live(let afterSelectHub) = bgBody.binding else {
      return XCTFail("選択後も .live が維持されるべきだが \(bgBody.binding) に遷移した")
    }
    XCTAssertTrue(afterSelectHub === initialHub)
  }
}
