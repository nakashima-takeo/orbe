import OrbeTerminalCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerReconnectTests {
  func testHomeGivesItsNumberToARunningTerminal() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    let home = try XCTUnwrap(wc.store.home?.tab)
    let (taken, latest) = (home.id, home.id + 100)

    tabTerminals.finishListing([
      try running(taken, kept: KeptTab(tabId: taken, workspaceId: back)), try running(latest),
    ])

    XCTAssertEqual(wc.regularWorkspaces[1].tabs.map(\.id), [taken], "シェルの ORBE_TAB と食い違う")
    XCTAssertEqual(terminal(taken)?.reconnections.map(\.id), [TerminalID(taken)])
    XCTAssertTrue(wc.store.home?.tab === home)
    XCTAssertGreaterThan(home.id, latest, "動いている端末の番号を、もう一度使っている")
  }

  func testANewTabGivesItsNumberToARunningTerminalAndStartsItsOwnCommand() throws {
    let wc = try open([])
    let taken = try XCTUnwrap(wc.openTab(workspaceIndex: 0, cwd: "/tmp", command: "make")).tabId
    let new = try XCTUnwrap(wc.current.selectedTab)
    let replaced = try XCTUnwrap(terminal(taken))
    pumpMain(until: { replaced.isInWindow }, "前提: 新しいタブの画面が出ている")

    tabTerminals.finishListing([try running(taken)])

    XCTAssertEqual(Set(wc.current.tabs.map(\.id)), [taken, new.id])
    XCTAssertGreaterThan(new.id, taken)
    XCTAssertEqual(terminal(taken)?.reconnections.map(\.id), [TerminalID(taken)])
    XCTAssertTrue(wc.current.selectedTab === new)
    pumpMain(until: { terminal(new.id)?.isInWindow == true }, "新しいタブの画面が出ない")
    let launches = try XCTUnwrap(terminal(new.id)).launches
    XCTAssertEqual(launches.map(\.command), ["make"])
    XCTAssertEqual(launches.map { $0.env["ORBE_TAB"] }, ["\(new.id)"])
    XCTAssertEqual(replaced.launches.count, 0)
    XCTAssertEqual(replaced.ending, .outOfWindow)
  }

  func testClosingANewTabBeforeTheListArrivesLeavesTheTerminalWithItsNumberRunning() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    let taken = try XCTUnwrap(wc.openTab(workspaceIndex: 0, cwd: "/tmp")).tabId
    _ = try wc.controlCloseTab(tabId: taken).get()

    tabTerminals.finishListing([try running(taken)])

    XCTAssertEqual(wc.current.tabs.map(\.id), [1, taken])
    XCTAssertNil(terminal(taken)?.ending)
  }

  func testAnUnavailableHostBeginsWaitingWorkAndKeepsTheClosedTabs() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    var begun = 0
    wc.whenListed { begun += 1 }

    tabTerminals.failConnecting()
    tabTerminals.finishCatchingUp()
    XCTAssertEqual(begun, 1)
    _ = try wc.controlCloseTab(tabId: 2).get()
    tabTerminals.finishListing([try running(2)])
    tabTerminals.finishCatchingUp()

    XCTAssertEqual(begun, 1)
    XCTAssertEqual(wc.current.tabs.map(\.id), [1])
    XCTAssertNotNil(terminal(2)?.ending, "閉じたタブのシェルが動き続けている")
    XCTAssertEqual(terminal(1)?.launches.count, 1)
  }
}
