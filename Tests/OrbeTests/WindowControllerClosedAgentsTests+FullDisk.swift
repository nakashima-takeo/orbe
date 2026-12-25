import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension WindowControllerClosedAgentsTests {
  private typealias Support = HarnessEngineTestSupport

  func testAConversationClosedOnAFullDiskIsRestoredWhole() throws {
    let wc = try controller()
    defer { finish(wc) }
    let (tab, id) = try openConversation(in: wc, saying: "first")

    try withFullDisk(in: harnessConversationsFolder()) {
      try hub(of: tab).submitHuman("!say second")
      pumpMain(until: { (try? messages(of: tab).count) == 2 }, "返答が届かない")
      wc.closeTab(tab, origin: .gesture)
      pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "会話が終わらない")

      XCTAssertEqual(
        try written(id, by: wc).map { Self.messages(in: $0.sessions[0].entries) }, ["first"],
        "前提: 書けていない")
      XCTAssertEqual(try messages(saved: id, in: wc.harnessConversationStore), ["first", "second"])
      let restored = try restore(id, in: wc)
      XCTAssertEqual(try messages(of: restored), ["first", "second"])
      XCTAssertFalse(
        try hub(of: restored).entries(forSession: "s1")
          .contains { if case .cancelled = $0 { true } else { false } },
        "終わった会話を、中断されたものとして開いている")
      wc.closeTab(restored, origin: .gesture)
      pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "会話が終わらない")
    }
    finish(wc)

    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    XCTAssertEqual(try messages(saved: id, in: store), ["first", "second"])
    XCTAssertNotNil(try store.loadConversation(id: id.uuidString).closure)
  }

  func testADormantConversationClosedOnAFullDiskStaysRestorable() throws {
    let wc = try controller()
    defer { finish(wc) }
    let (tab, id) = try openConversation(in: wc, saying: "first")
    let shutdown = wc.harnessHubRegistry.beginShutdown(conversationId: id.uuidString)
    XCTAssertNotNil(shutdown)
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "会話が終わらない")

    try withFullDisk(in: harnessConversationsFolder()) {
      wc.closeTab(tab, origin: .gesture)

      XCTAssertNil(try XCTUnwrap(written(id, by: wc)).closure, "前提: 書けていない")
      wc.showClosedAgentsPalette()
      XCTAssertEqual(
        wc.model.closedAgentsPalette?.items.map(\.anchorKey), ["harness:\(id.uuidString)"])
    }
    finish(wc)

    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    XCTAssertEqual(try store.listConversations(restorableOnly: true).map(\.id), [id.uuidString])
  }

  private func controller() throws -> WindowController {
    let folder = TestScratch.caseDir.path
    return try makeHarnessController(
      dirA: folder, dirB: folder,
      adapterCommand: "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude")
  }

  private func finish(_ wc: WindowController) {
    Support.shutdownAll(wc.harnessHubRegistry)
    wc.finalizeHarnessForTermination()
  }

  private func openConversation(
    in wc: WindowController, saying text: String
  ) throws -> (WorkspaceTab, UUID) {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: TestScratch.caseDir.path, firstInput: "!say \(text)"))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    pumpMain(until: { (try? messages(of: tab)) == [text] }, "返答が届かない")
    return (tab, try XCTUnwrap(tab.harnessBody).conversationId)
  }

  private func restore(_ id: UUID, in wc: WindowController) throws -> WorkspaceTab {
    wc.showClosedAgentsPalette()
    let palette = try XCTUnwrap(wc.model.closedAgentsPalette)
    XCTAssertEqual(palette.items.map(\.anchorKey), ["harness:\(id.uuidString)"])
    palette.activate()
    let tab = try XCTUnwrap(wc.current.tabs.first { $0.harnessBody?.conversationId == id })
    pumpMain(until: { (try? hub(of: tab)) != nil }, "会話が開かない")
    return tab
  }

  private struct NotOpen: Error {}

  private func hub(of tab: WorkspaceTab) throws -> HarnessHub {
    guard case .live(let hub) = tab.harnessBody?.binding else { throw NotOpen() }
    return hub
  }

  private func messages(of tab: WorkspaceTab) throws -> [String] {
    let hub = try hub(of: tab)
    guard Support.outcomeCount(in: hub) == Self.messages(in: hub.entries(forSession: "s1")).count
    else { throw NotOpen() }
    return Self.messages(in: hub.entries(forSession: "s1"))
  }

  private func messages(saved id: UUID, in store: HarnessConversationStore) throws -> [String] {
    try Self.messages(in: store.loadConversation(id: id.uuidString).sessions[0].entries)
  }

  private func written(_ id: UUID, by wc: WindowController) throws -> HarnessSavedConversation? {
    try wc.harnessConversationStore.database?.loadConversation(id: id.uuidString)
  }

  private nonisolated static func messages(in entries: [HarnessEntry]) -> [String] {
    entries.compactMap { if case .message(let text) = $0 { text } else { nil } }
  }
}
