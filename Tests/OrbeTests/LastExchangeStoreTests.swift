import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class LastExchangeStoreTests: OrbeTestCase {
  private func conversation(_ id: String, of command: String = "claude") throws
    -> SessionEvent.Agent
  {
    try XCTUnwrap(SessionEvent.Agent(command: command, sessionId: id))
  }

  private func hook(
    _ state: String, _ id: String, of command: String = "claude", turn: String? = "1",
    prompt: String? = nil, response: String? = nil
  ) throws -> ExchangeReport {
    try XCTUnwrap(
      ExchangeReport(
        AgentHookReport(
          agent: command, state: state, sessionId: id, turnId: turn, prompt: prompt,
          response: response)))
  }

  func testWhatWasReportedIsReadAfterOpeningAgain() throws {
    let long = String(repeating: "あ", count: Passage.byteLimit)
    var saved: LastExchange?
    do {
      let store = LastExchangeStore()
      store.record([
        try hook("working", "s-1", prompt: "1. a\n\t`b`"),
        try hook("working", "s-1", prompt: long),
        try hook("done", "s-1", response: "# 結果\n\n```\nx\n```"),
      ])
      saved = try store.exchange(of: conversation("s-1"))
    }

    let exchange = try XCTUnwrap(LastExchangeStore().exchange(of: conversation("s-1")))

    XCTAssertEqual(exchange, saved)
    XCTAssertEqual(exchange.prompt, Passage(long))
    XCTAssertEqual(exchange.prompt?.truncated, true)
    XCTAssertEqual(exchange.response, Passage("# 結果\n\n```\nx\n```"))
    XCTAssertEqual(exchange.relation, .undecided)
    XCTAssertEqual([exchange.promptTurn, exchange.latestTurn], ["1", "1"])
    XCTAssertTrue(exchange.isPromptAddedToRunningTurn)
  }

  func testConversationsAreKeptApartByCommandAndID() throws {
    let store = LastExchangeStore()
    store.record([
      try hook("working", "s-1", prompt: "a"), try hook("working", "s-2", prompt: "b"),
      try hook("working", "s-1", of: "codex", prompt: "c"),
    ])

    XCTAssertEqual(try store.exchange(of: conversation("s-1"))?.prompt, Passage("a"))
    XCTAssertEqual(try store.exchange(of: conversation("s-2"))?.prompt, Passage("b"))
    XCTAssertEqual(try store.exchange(of: conversation("s-1", of: "codex"))?.prompt, Passage("c"))

    store.remove([try conversation("s-1")])
    XCTAssertNil(try store.exchange(of: conversation("s-1")))
    XCTAssertNotNil(try store.exchange(of: conversation("s-1", of: "codex")))

    store.removeAll(except: [try conversation("s-2"), try conversation("s-9")])
    XCTAssertNil(try store.exchange(of: conversation("s-1", of: "codex")))
    XCTAssertEqual(try store.exchange(of: conversation("s-2"))?.prompt, Passage("b"))
  }

  func testAFailedWriteLeavesThePreviousExchange() throws {
    let store = LastExchangeStore()
    store.record([try hook("working", "s-1", prompt: "a")])

    try withFullDisk(in: XCTUnwrap(LastExchangeStore.folder)) {
      store.record([
        try hook("working", "s-1", prompt: String(repeating: "b", count: Passage.byteLimit))
      ])
      XCTAssertEqual(try store.exchange(of: conversation("s-1"))?.prompt, Passage("a"))
    }
    store.record([try hook("working", "s-1", prompt: "c")])
    XCTAssertEqual(try store.exchange(of: conversation("s-1"))?.prompt, Passage("c"))
  }

  func testADatabaseThatBreaksWhileRunningIsNoLongerUsed() throws {
    let prompt = String(repeating: "a", count: Passage.byteLimit)
    LastExchangeStore().record([
      try hook("working", "s-1", prompt: prompt), try hook("working", "s-2", prompt: prompt),
    ])
    let store = LastExchangeStore()
    let file = try XCTUnwrap(LastExchangeStore.folder).appendingPathComponent("db.sqlite")
    let handle = try FileHandle(forWritingTo: file)
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: 8192)
    try handle.write(contentsOf: Data(repeating: 0x5A, count: Int(size) - 8192))
    try handle.close()

    for id in ["s-1", "s-3"] {
      XCTAssertThrowsError(try store.exchange(of: conversation(id))) {
        XCTAssertTrue("\($0)".hasPrefix("the database broke while running: "), "\($0)")
      }
      store.record([try hook("working", "s-3", prompt: "b")])
    }
  }

  func testAnUnusableDatabaseIsNotTakenForNoExchange() throws {
    let folder = try XCTUnwrap(LastExchangeStore.folder)
    do {
      let newer = StateDatabase.open(
        folder: folder, version: 2, schema: "CREATE TABLE later (name TEXT)"
      ) { _ in }
      XCTAssertNotNil(newer.opened, "前提: 新しい版の DB がある")
    }
    let store = LastExchangeStore()

    store.record([try hook("working", "s-1", prompt: "a")])
    store.removeAll(except: [])

    XCTAssertThrowsError(try store.exchange(of: conversation("s-1"))) {
      XCTAssertTrue("\($0)".hasPrefix("the database is version 2, newer than"), "\($0)")
    }
  }
}
