import AppKit
import OrbeSound
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class WindowControllerReportAgentTests: OrbeTestCase {

  func makeControllerAndTab(window: OrbeWindow = OrbeWindow()) throws -> (
    WindowController, WorkspaceTab
  ) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: window)
    let tab = try XCTUnwrap(wc.current.tabs.first)
    return (wc, tab)
  }

  func launchWithoutFirstRun(window: OrbeWindow = OrbeWindow()) throws -> WindowController {
    let (wc, _) = try makeControllerAndTab(window: window)
    wc.dismissPalette()
    return wc
  }

  private func makeControllerAndTwoTabs(window: OrbeWindow) throws -> (
    WindowController, [WorkspaceTab]
  ) {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [tab, tab])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: window)
    XCTAssertEqual(wc.current.tabs.count, 2)
    wc.current.tabs.forEach { $0.recordMaterializationStarted() }
    let tabs = try wc.current.tabs.map { try XCTUnwrap($0) }
    return (wc, tabs)
  }

  func makeControllerAndTwoActivatedWorkspaces() throws -> (WindowController, [WorkspaceTab]) {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "origin", rootPath: "/tmp", activeTab: 0, tabs: [tab]),
        WorkspaceState(name: "active", rootPath: "/tmp", activeTab: 0, tabs: [tab]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    _ = wc.session.controlActivateWorkspace(
      workspaceId: try XCTUnwrap(wc.regularWorkspaces.last).id)
    XCTAssertTrue(wc.regularWorkspaces.allSatisfy(\.activated), "前提: どちらも activate 済み")
    let tabs = try wc.regularWorkspaces.map {
      try XCTUnwrap($0.tabs.first)
    }
    return (wc, tabs)
  }

  func makeControllerAndDormantTab() throws -> (WindowController, WorkspaceTab) {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [tab]),
        WorkspaceState(name: "dormant", rootPath: "/tmp", activeTab: 0, tabs: [tab]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let dormant = try XCTUnwrap(wc.regularWorkspaces.last)
    XCTAssertFalse(dormant.activated, "前提: 復元直後の未切替 workspace は休眠")
    return (wc, try XCTUnwrap(dormant.tabs.first))
  }

  func testTransientFiresOnlyOnWaitingOrDoneChange() throws {
    let (wc, tab) = try makeControllerAndTab()
    XCTAssertFalse(wc.window.isKeyWindow, "前提: 背面（非 key）なので見ているタブの抑制は効かない")
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))
    XCTAssertNil(wc.attentionStore.transient, "working への変化では立てない")

    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))
    let transient = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(transient.row?.source, .tab(tab.id))
    XCTAssertEqual(transient.row?.state, "waiting")
    XCTAssertEqual(transient.row?.message, "q")

    wc.attentionStore.transient = nil
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))
    XCTAssertNil(wc.attentionStore.transient, "同値報告（変化なし）では立てない")

    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))
    XCTAssertEqual(wc.attentionStore.transient?.row?.state, "done")

    wc.attentionStore.transient = nil
    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "clear"))
    XCTAssertNil(wc.attentionStore.transient, "clear では立てない")

    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "working", completion: AgentHookReport.Completion(message: "b")))
    XCTAssertNil(wc.attentionStore.transient, "バックグラウンドの作業を残した応答の終わりだけでは立てない")
    tab.terminalBody!.applyProgramStatus(ProgramStatus(state: .done, app: "claude-code"))
    XCTAssertEqual(wc.attentionStore.transient?.row?.message, "b", "完了の通知がそろうと立てる")

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))
    tab.terminalBody!.applyProgramStatus(
      ProgramStatus(state: .blocked, app: "claude-code", message: "approve"))
    XCTAssertEqual(wc.attentionStore.transient?.row?.message, "approve", "端末への通知で始まる待ちでも立てる")
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q", source: "notification")))

    tab.terminalBody!.applyProgramStatus(ProgramStatus(state: .error, app: "codex"))
    XCTAssertEqual(wc.attentionStore.transient?.row?.state, "done", "通知だけで状態が決まる CLI でも立てる")
    wc.attentionStore.transient = nil
    tab.terminalBody!.applyProgramStatus(
      ProgramStatus(state: .error, app: "codex", message: "usage limit"))
    XCTAssertNil(wc.attentionStore.transient, "状態が変わらない通知では立てない")
    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "codex", state: "done"))
    XCTAssertNil(wc.attentionStore.transient, "通知だけで状態が決まる CLI の hook の報告では立てない")
    XCTAssertEqual(
      sound.played.map(\.event), [.waiting, .done, .done, .waiting, .done], "音もピルと同じ変化でだけ鳴る")
  }

  func testTransientSuppressedOnVisibleTab() throws {
    let window = OrbeWindowFake()
    let (wc, tab) = try makeControllerAndTab(window: window)
    window.isKey = true
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)

    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "q")))
    XCTAssertNil(wc.attentionStore.transient, "見ているタブの waiting ではピルを立てない")
    wc.flushChrome()
    wc.session.attention.refresh()
    XCTAssertEqual(wc.attentionStore.rows.map(\.source), [.tab(tab.id)], "抑制するのはピルだけ（一覧は従来どおり）")
    XCTAssertEqual(wc.statusModel.rollup.map(\.state), ["waiting"])

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "clear"))
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))
    XCTAssertNil(wc.attentionStore.transient, "見ているタブの done でもピルを立てない")
    XCTAssertEqual(tab.agentState, "idle", "done のフォーカス消費は従来どおり効く")
    wc.flushChrome()
    wc.session.attention.refresh()
    XCTAssertTrue(wc.attentionStore.rows.isEmpty)
    XCTAssertEqual(wc.statusModel.rollup.map(\.state), ["idle"])
    XCTAssertTrue(sound.played.isEmpty, "見ているタブでは音も鳴らさない")
  }

  func testSuppressionKeepsExistingTransient() throws {
    let window = OrbeWindowFake()
    let (wc, tabs) = try makeControllerAndTwoTabs(window: window)
    window.isKey = true

    wc.deliverReport(
      tab: tabs[1],
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "bg")))
    XCTAssertEqual(wc.attentionStore.transient?.row?.source, .tab(tabs[1].id))

    wc.deliverReport(
      tab: tabs[0],
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "fg")))
    XCTAssertEqual(wc.attentionStore.transient?.row?.source, .tab(tabs[1].id), "抑制は既存のピルを消さない")

    wc.deliverReport(
      tab: tabs[1],
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))
    XCTAssertEqual(wc.attentionStore.transient?.row?.state, "done", "入力待ちのピルが完了に替わる")
  }

  func testClickingANoticeMovesToTheTabUnlessTheScreenMustStayOpen() throws {
    let (wc, tabs) = try makeControllerAndTwoActivatedWorkspaces()
    let shown = wc.current.id
    let row = AttentionRow(
      source: .tab(tabs[0].id), workspaceName: "origin", title: "tab", state: "waiting",
      message: nil,
      stateChangedAt: Date())

    let clickKeeps = { (screen: AppShellModel.Overlay) in
      wc.focusAttentionRow(row)
      XCTAssertEqual(wc.presentedOverlay, screen, "\(screen): 画面は開いたまま")
      XCTAssertEqual(wc.current.id, shown, "\(screen): 別の workspace のタブへ移らない")
    }

    for modal in [AppShellModel.Overlay.languageSelect, .onboarding, .updateChanges] {
      wc.model.overlay = modal
      clickKeeps(modal)
    }

    wc.showWorkspaceCreate(name: nil)
    let form = try XCTUnwrap(wc.model.workspaceCreate)
    form.onClone = { _, _, _ in }
    form.setSource(.clone)
    form.setCloneURL("https://example.invalid/owner/repo.git")
    form.submit()
    XCTAssertTrue(form.isCloning, "前提: clone 中")
    clickKeeps(.workspaceCreate)

    wc.showWorktreePalette()
    let palette = try XCTUnwrap(wc.model.worktreePalette)
    palette.isPreparing = true
    clickKeeps(.worktreePalette)

    palette.isPreparing = false
    wc.focusAttentionRow(row)
    XCTAssertEqual(wc.presentedOverlay, .none, "作業が走っていなければ画面を閉じる")
    XCTAssertTrue(wc.activeTab === tabs[0], "そのタブへ移る")
    XCTAssertTrue(wc.window.firstResponder === wc.surfaceView(of: tabs[0]), "そのタブの端末がフォーカスを受ける")
  }
}
