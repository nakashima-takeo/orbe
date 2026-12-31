import OrbeSound
import OrbeTerminalWire
import XCTest

@testable import Orbe

private struct MixedBackgroundFixture {
  let wc: WindowController
  let workspace: Workspace
  let live: WorkspaceTab
}

extension WindowControllerReportAgentTests {
  private func makeControllerAndMixedBackground() throws -> MixedBackgroundFixture {
    let dormantAgent = TabState(
      cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: "sleeping"),
      explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "mixed", rootPath: "/tmp", activeTab: 0,
          tabs: [dormantAgent]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let workspace = try XCTUnwrap(wc.workspaces.first { $0.name == "mixed" })
    workspace.lastUsedAt = Date(timeIntervalSinceReferenceDate: 9_000)
    let tabId = try wc.session.controlSpawn(
      workspaceId: workspace.id, cwd: nil, command: nil, openedByJob: false
    ).get()
    let live = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    XCTAssertFalse(wc.current === workspace)
    XCTAssertTrue(workspace.activated)
    XCTAssertEqual(workspace.tabs.filter(\.activated).count, 1)
    XCTAssertEqual(workspace.tabs.filter { !$0.activated }.count, 1)
    XCTAssertEqual(workspace.dormantAgentCount(), 1)
    return MixedBackgroundFixture(wc: wc, workspace: workspace, live: live)
  }

  func testBackgroundMixedWaitingReachesAttentionTransientSoundAndTopBar() throws {
    let fixture = try makeControllerAndMixedBackground()
    let activeBefore = fixture.wc.current
    let stampBefore = fixture.workspace.lastUsedAt
    let sound = try XCTUnwrap(fixture.wc.soundPlayer as? SoundPlayerFake)
    fixture.wc.dismissPalette()
    fixture.wc.showAttentionPalette()
    let palette = try XCTUnwrap(fixture.wc.model.attentionPalette)

    fixture.wc.deliverReport(
      tab: fixture.live,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "question")))
    fixture.wc.flushChrome()
    fixture.wc.session.attention.refresh()

    XCTAssertEqual(fixture.wc.attentionStore.rows.map(\.source), [.tab(fixture.live.id)])
    XCTAssertEqual(palette.render.rows.map(\.enabled), [true], "開いている一覧に、確認待ちが出ない")
    XCTAssertEqual(fixture.wc.attentionStore.transient?.row?.source, .tab(fixture.live.id))
    XCTAssertEqual(sound.played.last?.event, .waiting)
    XCTAssertEqual(fixture.wc.statusModel.rollup.map(\.state), ["waiting"])
    XCTAssertEqual(fixture.wc.statusModel.rollup.map(\.count), [1])
    XCTAssertTrue(
      fixture.wc.statusModel.strip.glyphs.allSatisfy { $0 == nil },
      "背景 workspace の live は横断 rollup には入るが、現在 workspace のタブ列には漏らさない")
    XCTAssertTrue(fixture.wc.current === activeBefore, "背景報告で前面 workspace を奪わない")
    XCTAssertEqual(fixture.workspace.lastUsedAt, stampBefore, "背景 materialize/report で MRU を動かさない")
    XCTAssertEqual(fixture.workspace.dormantAgentCount(), 1, "既存の復元タブは休眠のまま")
  }

  func testClosingLastLiveBackgroundTabRetractsAttentionAndReturnsWorkspaceToDormant() throws {
    let fixture = try makeControllerAndMixedBackground()
    let stampBefore = fixture.workspace.lastUsedAt
    fixture.wc.deliverReport(
      tab: fixture.live,
      report: AgentHookReport(
        agent: "claude", state: "waiting", sessionId: nil,
        message: AgentMessage(text: "question")))
    fixture.wc.session.attention.refresh()
    let liveTab = try XCTUnwrap(fixture.workspace.tabs.first { $0.activated })

    fixture.wc.session.closeTab(liveTab, origin: .controlAPI)
    fixture.wc.flushChrome()
    fixture.wc.session.attention.refresh()

    XCTAssertFalse(fixture.workspace.activated)
    XCTAssertEqual(fixture.workspace.tabs.count, 1)
    XCTAssertEqual(fixture.workspace.dormantAgentCount(), 1)
    XCTAssertTrue(fixture.wc.attentionStore.rows.isEmpty)
    XCTAssertTrue(fixture.wc.statusModel.rollup.isEmpty)
    XCTAssertEqual(fixture.wc.attentionStore.transient?.retracted, true)
    XCTAssertEqual(fixture.workspace.lastUsedAt, stampBefore)
    let row = try XCTUnwrap(
      fixture.wc.session.controlListWorkspaces().first {
        workspaceUUID($0["id"]) == fixture.workspace.id
      })
    XCTAssertEqual(row["activated"] as? Bool, false)
    XCTAssertEqual(row["dormantAgentCount"] as? Int, 1)
    fixture.wc.showWorkspacePalette()
    let workspaceIndex = try XCTUnwrap(
      fixture.wc.workspaces.firstIndex { $0 === fixture.workspace })
    let item = try XCTUnwrap(
      fixture.wc.model.workspacePalette?.items.first { $0.index == workspaceIndex })
    XCTAssertTrue(item.live.dormant)
    XCTAssertEqual(item.live.rollup.map(\.state), ["dormant"])
    XCTAssertEqual(item.live.rollup.map(\.count), [1])
  }

  func testBackgroundPlainShellSpawnLiftsRowDimmingWhilePaletteIsOpen() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "sleeping", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(
              cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: "s"),
              explicitTitle: nil)
          ]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let sleeping = try XCTUnwrap(wc.workspaces.first { $0.name == "sleeping" })
    wc.showWorkspacePalette()
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0 === sleeping })
    func live() throws -> WorkspacePaletteModel.LiveState {
      try XCTUnwrap(wc.model.workspacePalette?.items.first { $0.index == index }).live
    }
    XCTAssertTrue(try live().dormant, "前提: 配下のタブを一度も起こしていない")
    wc.flushChrome()

    _ = try wc.session.controlSpawn(
      workspaceId: sleeping.id, cwd: nil, command: nil, openedByJob: false
    )
    .get()
    wc.flushChrome()

    XCTAssertFalse(try live().dormant, "素シェル 1 枚の起床で行の減光が解ける")
    XCTAssertEqual(try live().rollup.map(\.state), ["dormant"], "未消費チケットは残る")
  }

  func testOpenWorkspacePaletteSubmenuSurvivesAgentStateChange() throws {
    let fixture = try makeControllerAndMixedBackground()
    let wc = fixture.wc
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0 === fixture.workspace })
    palette.render.onDown()
    XCTAssertTrue(palette.render.onRight(), "詳細メニューへ潜る")
    XCTAssertEqual(palette.render.breadcrumb, "‹ mixed")

    wc.deliverReport(
      tab: fixture.live, report: AgentHookReport(agent: "claude", state: "working"))
    wc.flushChrome()

    XCTAssertEqual(palette.render.breadcrumb, "‹ mixed", "追随は詳細メニューから引き戻さない")

    palette.goBack()
    let item = try XCTUnwrap(palette.items.first { $0.index == index })
    XCTAssertEqual(
      item.live.rollup.map(\.state), ["working", "dormant"], "戻った一覧に最新のチップが出る")
  }
}
