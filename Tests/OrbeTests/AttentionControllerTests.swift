import OrbeTestSupport
import XCTest

@testable import Orbe

final class AttentionControllerTests: OrbeTestCase {
  let sound = SoundPlayerFake()
  let user = UserPresenceFake()

  func startWithTwoTabs() throws -> SessionController {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: "/tmp", activeTab: 0,
              tabs: [.terminal(cwd: "/tmp"), .terminal(cwd: "/tmp")]),
            WorkspaceState(name: "back", rootPath: "/tmp", activeTab: 0, tabs: []),
          ])))
    let session = SessionController(
      terminals: TabTerminalsFake(), soundPlayer: sound, presence: user.presence)
    session.start()
    pumpMain(until: { session.current.tabs.allSatisfy(\.activated) }, "前提: 2 つのタブが起動している")
    return session
  }

  @MainActor func testWithoutAScreenEveryChangeIsNotifiedAndDoneIsKeptUntilSeen() throws {
    let session = try startWithTwoTabs()
    let (selected, other) = (session.current.tabs[0], session.current.tabs[1])
    let attention = session.attention

    setReportedState(selected, "done")
    XCTAssertEqual(attention.list.transient?.row?.source, .tab(selected.id))
    XCTAssertEqual(attention.list.transient?.arrivedCount, 0, "届いた瞬間の件数に、その知らせを含めた")
    setReportedState(other, "waiting")
    XCTAssertEqual(attention.list.transient?.row?.source, .tab(other.id))
    XCTAssertEqual(sound.played.map(\.event), [.done, .waiting])
    pumpMain(until: { attention.list.count == 2 }, "一覧が更新されない")

    attention.screenDidChange(ScreenVisibility(isKey: true))
    XCTAssertEqual(selected.agentState, "idle")
    session.select(.tab(other))
    XCTAssertEqual(other.agentState, "waiting")
    pumpMain(until: { attention.list.rows.map(\.source) == [.tab(other.id)] }, "既読が一覧に響かない")
    setReportedState(other, "done")
    XCTAssertEqual(other.agentState, "idle")
    XCTAssertEqual(sound.played.count, 2, "見ているタブの完了で鳴らした")

    attention.screenDidChange(ScreenVisibility())
    setReportedState(other, "done")
    XCTAssertEqual(other.agentState, "done")
    XCTAssertEqual(sound.played.count, 3)
  }

  @MainActor func testRenamesReachTheListWithoutAnyOtherChange() throws {
    let session = try startWithTwoTabs()
    let front = session.current.tabs[0]
    let backIndex = try XCTUnwrap(session.workspaces.firstIndex { $0.name == "back" })
    let opened = session.openTab(workspaceIndex: backIndex, cwd: nil, selection: .unselected)
    XCTAssertNotNil(opened, "前提")
    let back = try XCTUnwrap(session.workspaces[backIndex].tabs.first)
    pumpMain(until: { back.activated }, "前提: 背後のタブが起動している")
    setReportedState(front, "waiting")
    setReportedState(back, "waiting")
    pumpMain(until: { session.attention.list.count == 2 }, "前提: 2 つのタブが一覧に載る")
    let row = { (tab: WorkspaceTab) in
      session.attention.list.rows.first { $0.source == .tab(tab.id) }
    }

    session.renameWorkspace(backIndex, to: "back 2")
    nextTurn()
    XCTAssertEqual(row(back)?.workspaceName, "back 2")

    session.renameWorkspace(session.activeWorkspace, to: "main 2")
    nextTurn()
    XCTAssertEqual(row(front)?.workspaceName, "main 2")

    session.renameTab(front, to: "tab 2")
    nextTurn()
    XCTAssertEqual(row(front)?.title, "tab 2")
  }

  @MainActor func testPeekingAtATabDoesNotCarryOverToTheNextTab() throws {
    let session = try startWithTwoTabs()
    let (peeked, next) = (session.current.tabs[0], session.current.tabs[1])
    session.setShowsEditor(true)
    session.attention.screenDidChange(ScreenVisibility(isKey: true, peekedTab: peeked))
    XCTAssertTrue(session.attention.visibleTab === peeked, "前提")
    setReportedState(next, "done")

    session.select(.tab(next), inWorkspaceAt: 0, inEditor: true)

    XCTAssertEqual(next.agentState, "done", "エディターで隠れているタブを、見ているとみなした")
  }
}
