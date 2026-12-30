import AppKit
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerReportAgentTests {
  private func done(_ wc: WindowController, _ tab: WorkspaceTab) {
    wc.deliverReport(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))
  }

  func testDoneWhileTheEditorCoversTheTerminalIsNotifiedAndKeptUntilClosed() throws {
    let window = OrbeWindowFake()
    let (wc, tab) = try makeControllerAndTab(window: window)
    window.isKey = true
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    wc.toggleEditorFace()
    XCTAssertNil(wc.visibleTab, "エディターで見せている間は見ているタブに数えない")

    done(wc, tab)
    XCTAssertEqual(wc.attentionStore.transient?.row?.state, "done", "知らせが出る")
    XCTAssertEqual(sound.played.map(\.event), [.done], "音が鳴る")
    XCTAssertEqual(tab.agentState, "done", "done の印が残る")

    wc.toggleEditorFace()
    XCTAssertTrue(wc.visibleTab === tab)
    XCTAssertEqual(tab.agentState, "idle", "端末が出たら消える")
  }

  func testPeekingCountsAsLookingAtTheTab() throws {
    let window = OrbeWindowFake()
    let wc = try launchWithoutFirstRun(window: window)
    let tab = try XCTUnwrap(wc.current.tabs.first)
    let option = OptionHoldDriver(wc)
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    window.isKey = true
    wc.toggleEditorFace()
    done(wc, tab)
    XCTAssertEqual(tab.agentState, "done", "前提: エディターの間の done は残る")

    option.hold()

    XCTAssertTrue(wc.visibleTab === tab, "透かしている間は見ているタブ")
    XCTAssertEqual(tab.agentState, "idle", "見ているタブの done の印は消える")

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))
    wc.attentionStore.transient = nil
    let played = sound.played.count
    done(wc, tab)
    XCTAssertEqual(sound.played.count, played, "音は鳴らない")
    XCTAssertNil(wc.attentionStore.transient, "知らせは出ない")

    option.send([])
    XCTAssertNil(wc.visibleTab, "離すとエディターに戻り、見ているタブでなくなる")
  }

  private struct Background {
    let wc: WindowController
    let a: WorkspaceTab
    let c: WorkspaceTab
  }

  private func doneInTheBackgroundWorkspace() throws -> Background {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "here", rootPath: "/tmp", activeTab: 0, tabs: [tab]),
        WorkspaceState(name: "there", rootPath: "/tmp", activeTab: 0, tabs: [tab, tab]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    let wc = WindowController(window: window)
    let there = try XCTUnwrap(wc.workspaces.first { $0.name == "there" })
    let (a, c) = (there.tabs[0], there.tabs[1])
    _ = wc.session.controlActivateWorkspace(workspaceId: there.id)
    pumpMain(until: { c.activated }, "隠れたタブが起きる")
    wc.session.switchWorkspace(to: try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "here" }))
    window.isKey = true
    done(wc, a)
    done(wc, c)
    XCTAssertEqual([a.agentState, c.agentState], ["done", "done"], "前提: 背景の workspace の done は残る")
    return Background(wc: wc, a: a, c: c)
  }

  func testMovingToATabInAnotherWorkspaceKeepsTheDoneOfItsSelectedTab() throws {
    let bg = try doneInTheBackgroundWorkspace()
    let (wc, a, c) = (bg.wc, bg.a, bg.c)

    _ = wc.session.controlFocusTab(tabId: c.id)

    XCTAssertTrue(wc.activeTab === c)
    XCTAssertEqual(c.agentState, "idle", "移り先の done は消える")
    XCTAssertEqual(a.agentState, "done", "移り先ではないタブを途中で見ているタブにしない")
  }

  func testOpeningAFileInAnotherWorkspaceKeepsTheDoneOfBothTabs() throws {
    let bg = try doneInTheBackgroundWorkspace()
    let (wc, a, c) = (bg.wc, bg.a, bg.c)
    let file = try caseFile("a.txt", "a")

    guard case .success = wc.controlOpenFile(tabId: c.id, path: file.path) else {
      return XCTFail("open_file は success")
    }

    XCTAssertTrue(wc.activeTab === c)
    XCTAssertEqual(c.agentState, "done", "エディターで見せているタブの done は残る")
    XCTAssertEqual(a.agentState, "done", "移り先ではないタブを途中で見ているタブにしない")
  }
}
