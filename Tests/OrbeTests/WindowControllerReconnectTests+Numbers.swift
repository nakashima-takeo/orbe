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
    let taken = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: "/tmp", command: "make"))
      .tabId
    let new = try XCTUnwrap(wc.activeTab)
    let replaced = try XCTUnwrap(terminal(taken))
    pumpMain(until: { replaced.isInWindow }, "前提: 新しいタブの画面が出ている")

    tabTerminals.finishListing([try running(taken)])

    XCTAssertEqual(Set(wc.current.tabs.map(\.id)), [taken, new.id])
    XCTAssertGreaterThan(new.id, taken)
    XCTAssertEqual(terminal(taken)?.reconnections.map(\.id), [TerminalID(taken)])
    XCTAssertTrue(wc.activeTab === new)
    pumpMain(until: { terminal(new.id)?.isInWindow == true }, "新しいタブの画面が出ない")
    let launches = try XCTUnwrap(terminal(new.id)).launches
    XCTAssertEqual(launches.map(\.command), ["make"])
    XCTAssertEqual(launches.map { $0.env["ORBE_TAB"] }, ["\(new.id)"])
    XCTAssertEqual(replaced.launches.count, 0)
    XCTAssertEqual(replaced.ending, .outOfWindow)
  }

  func testARenumberedTabThatWasChosenStartsEvenInTheBackground() throws {
    let wc = try open([.terminal(cwd: "/tmp")])
    let tab = try XCTUnwrap(wc.activeTab)
    let taken = tab.id
    pumpMain(until: { terminal(taken)?.isInWindow == true }, "前提: タブの画面が出ている")
    let indexes = try [back, front].map { id in
      try XCTUnwrap(wc.workspaces.firstIndex { $0.id == id })
    }
    wc.session.switchWorkspace(to: indexes[0])

    tabTerminals.finishListing([
      try running(taken, kept: KeptTab(tabId: taken, workspaceId: back))
    ])

    XCTAssertNotEqual(tab.id, taken)
    XCTAssertEqual(terminal(tab.id)?.launches.count, 1)
    XCTAssertNil(terminal(tab.id)?.view, "表示していないタブの画面を作っている")
    wc.session.switchWorkspace(to: indexes[1])
    XCTAssertEqual(terminal(tab.id)?.launches.count, 1)
    XCTAssertEqual(terminal(tab.id)?.isInWindow, true)
  }

  func testATabWhoseNumberIsUsedByAnotherTabsTerminalStartsWithANewNumber() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 5), .terminal(cwd: "/tmp", id: 6)])
    let waiting = wc.current.tabs[1]

    tabTerminals.finishListing([
      try running(5), try running(6, kept: KeptTab(tabId: 5, workspaceId: front)),
    ])

    pumpMain(until: { waiting.activated }, "選んでいないタブが起動しない")
    XCTAssertGreaterThan(waiting.id, 6)
    XCTAssertEqual(terminal(waiting.id)?.launches.count, 1)
    XCTAssertEqual(terminal(6)?.launches.count, 0, "端末ホストが使っている番号で起動している")
  }

  func testInputForAnEndedShellIsDiscardedOnlyWhenItsHostWasAlreadyRunning() throws {
    for isRemainingHost in [true, false] {
      let wc = try open([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
      let new = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: "/tmp")).tabId
      for tab in wc.current.tabs { tab.terminalBody?.terminal.paste("ls") }

      tabTerminals.finishListing([try running(2)], isRemainingHost: isRemainingHost)

      let held = [TabTerminalFake.Input.text("ls")]
      XCTAssertEqual(
        terminal(1)?.inputs, isRemainingHost ? [] : held, "前から動いている: \(isRemainingHost)")
      XCTAssertEqual(terminal(2)?.inputs, held, "動いているシェルに宛てた入力を捨てている")
      XCTAssertEqual(terminal(new)?.inputs, held, "新しいタブに宛てた入力を捨てている")
    }
  }

  func testClosingANewTabBeforeTheListArrivesLeavesTheTerminalWithItsNumberRunning() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    let taken = try XCTUnwrap(wc.session.openTab(workspaceIndex: 0, cwd: "/tmp")).tabId
    _ = try wc.session.controlCloseTab(tabId: taken).get()

    tabTerminals.finishListing([try running(taken)])

    XCTAssertEqual(wc.current.tabs.map(\.id), [1, taken])
    XCTAssertNil(terminal(taken)?.ending)
  }

  func testAnUnavailableHostBeginsWaitingWorkAndKeepsTheClosedTabs() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    var begun = 0
    wc.session.whenListed { begun += 1 }

    tabTerminals.failConnecting()
    tabTerminals.finishCatchingUp()
    XCTAssertEqual(begun, 1)
    _ = try wc.session.controlCloseTab(tabId: 2).get()
    tabTerminals.finishListing([try running(2)])
    tabTerminals.finishCatchingUp()

    XCTAssertEqual(begun, 1)
    XCTAssertEqual(wc.current.tabs.map(\.id), [1])
    XCTAssertNotNil(terminal(2)?.ending, "閉じたタブのシェルが動き続けている")
    XCTAssertEqual(terminal(1)?.launches.count, 1)
  }
}
