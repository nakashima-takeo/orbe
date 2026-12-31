import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension SessionControllerLastExchangeTests {
  func testAConversationIsForgottenWhenTheLastTabWithItCloses() throws {
    save([1, 2, 3, 4].map { .terminal(cwd: "/tmp", id: $0) })
    let session = start()
    for (tabId, sessionId) in [(1, "s-1"), (2, "s-1"), (3, "s-3"), (4, "s-4")] {
      session.select(try XCTUnwrap(session.controlResolveTab(tabId)))
      try deliver(answered(sessionId, "直して", "済み"), to: tabId)
    }

    _ = session.controlCloseTab(tabId: 1)
    XCTAssertTrue(try hasExchange("s-1"), "別のタブが持っている")
    _ = session.controlCloseTab(tabId: 2)
    XCTAssertFalse(try hasExchange("s-1"))
    _ = session.controlCloseTab(tabId: 3)
    XCTAssertFalse(try hasExchange("s-3"))
    XCTAssertTrue(try hasExchange("s-4"))

    session.closeWorkspace(0, origin: .gesture)
    XCTAssertFalse(try hasExchange("s-4"))
  }

  func testLeftoversAreForgottenOnceTheRunningTabsAreKnown() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    let recorded = ["s-1", "s-2", "s-3"]
    func record() throws {
      let session = start()
      session.lastExchanges.record(
        recorded.compactMap {
          ExchangeReport(
            AgentHookReport(agent: "claude", state: "working", sessionId: $0, prompt: "直して"))
        })
      XCTAssertEqual(try recorded.filter(hasExchange), recorded)
      disconnect()
    }
    let dormant = TabState.terminal(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 2)
    let running = RunningTerminal(
      id: TerminalID(3), title: nil, workingDirectory: "/tmp",
      kept: try KeptTab(tabId: 3, agent: AgentSession(command: "claude", sessionId: "s-2"))
        .encoded())

    try record()
    save([.terminal(cwd: "/tmp", id: 1)], hidden: [dormant])
    start(isListing: true)
    XCTAssertEqual(try recorded.filter(hasExchange), recorded, "動いている端末が、まだ分からない")
    tabTerminals.finishListing([running])
    XCTAssertEqual(try recorded.filter(hasExchange), ["s-1", "s-2"])

    try record()
    try Data("{".utf8).write(to: workspacesFile())
    start(isListing: true)
    tabTerminals.finishListing()
    XCTAssertEqual(try recorded.filter(hasExchange), recorded, "保存したタブが分からない")
  }

  func testAConversationThatHasEndedIsForgottenWhenItsTabCloses() throws {
    save([1, 2, 3].map { .terminal(cwd: "/tmp", id: $0) })
    let session = start()
    try deliver(answered("s-1", "直して", "済み") + [hook("claude", "clear", "s-1")], to: 1)
    try deliver(answered("s-2", "直して", "済み"), to: 2)
    try deliver(
      [hook("claude", "clear", "s-2"), hook("claude", "idle", "s-3")]
        + answered("s-3", "直して", "済み"), to: 2)
    let recorded = ["s-1", "s-2", "s-3"]
    XCTAssertEqual(try recorded.filter(hasExchange), recorded, "閉じるまでは残る")

    _ = session.controlCloseTab(tabId: 1)
    XCTAssertEqual(try recorded.filter(hasExchange), ["s-2", "s-3"], "終わった会話")
    _ = session.controlCloseTab(tabId: 2)
    XCTAssertEqual(try recorded.filter(hasExchange), [], "別の会話に替わる前の会話")
  }

  func testAConversationThatEndsAfterReopeningIsForgottenWhenItsTabCloses() throws {
    save([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    start()
    try deliver(answered("s-1", "直して", "済み"), to: 1)
    let kept = try XCTUnwrap(tabTerminals.made.last { $0.tabId == 1 }?.kept)

    let session = start(isListing: true)
    tabTerminals.finishListing([
      RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: kept)
    ])
    XCTAssertTrue(try hasExchange("s-1"))
    try deliver([hook("claude", "clear", "s-1")], to: 1)
    _ = session.controlCloseTab(tabId: 1)

    XCTAssertFalse(try hasExchange("s-1"))
  }

  func testAConversationThatAnotherTabHasHadIsForgottenWhenThatTabCloses() throws {
    save([1, 2, 3].map { .terminal(cwd: "/tmp", id: $0) })
    let session = start()
    try deliver(answered("s-1", "直して", "済み") + [hook("claude", "clear", "s-1")], to: 1)
    try deliver(answered("s-1", "続けて", "済み"), to: 2)

    _ = session.controlCloseTab(tabId: 2)
    XCTAssertTrue(try hasExchange("s-1"))
    _ = session.controlCloseTab(tabId: 1)
    XCTAssertFalse(try hasExchange("s-1"))
  }
}
