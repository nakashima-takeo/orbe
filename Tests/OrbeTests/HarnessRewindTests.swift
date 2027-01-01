import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessRewindTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private(set) var store: HarnessConversationStore!
  private(set) var registry: HarnessHubRegistry!
  let provider = StubHarnessContextProvider()

  override func setUpWithError() throws {
    try super.setUpWithError()
    store = HarnessConversationStore.open()
    registry = HarnessHubRegistry(store: store)
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
  }

  override func tearDownWithError() throws {
    Support.shutdownAll(registry)
    store.close()
    try super.tearDownWithError()
  }

  func testTheAgentKnowsNothingAfterTheRewoundUtteranceEvenAfterReopening() throws {
    for kind in HarnessAgentKind.allCases {
      let hub = try open(kind)
      for word in ["りんご", "みかん", "ぶどう"] { say(word, in: hub) }

      try rewind(hub, to: "ぶどう", sending: "!recall 一度目")

      assertMemory(of: hub, has: ["りんご", "みかん"], lacks: ["ぶどう"], "\(kind)")
      let reopened = try reopen(hub)
      XCTAssertEqual(utterances(in: reopened), ["りんご", "みかん", "!recall 一度目"], "\(kind)")

      send("!recall 開き直した後", in: reopened)
      assertMemory(of: reopened, has: ["りんご", "みかん", "一度目"], lacks: ["ぶどう"], "\(kind)")
      try rewind(reopened, to: "みかん", sending: "!recall 二度目")

      assertMemory(of: reopened, has: ["りんご"], lacks: ["みかん", "一度目"], "\(kind)")
      XCTAssertEqual(utterances(in: reopened), ["りんご", "!recall 二度目"], "\(kind)")
    }
  }

  func testRewindingReturnsToTheCLIAndModelOfThatTime() throws {
    let hub = try open(.claude)
    say("りんご", in: hub)
    XCTAssertEqual(
      try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) },
      .switched("fake-large"))
    say("みかん", in: hub)
    XCTAssertEqual(
      try Support.awaitMain { await hub.handoffRoot(to: .codex) },
      .switched(kind: .codex, model: "fake-small"))
    send(try startChild("!say 子の報告") + "\nぶどう", in: hub)
    awaitRest(of: hub)
    XCTAssertNotNil(hub.sessionSnapshot(id: "s2"), "前提: 子がいる")
    hub.submitHuman("!permission 進行中")
    let inquiry = try Support.waitForPermission(in: hub, title: "進行中")
    XCTAssertEqual(
      try Support.awaitMain { await hub.handoffRoot(to: .agy) }, .appliesNextTurn)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    awaitRest(of: hub)

    try rewind(hub, to: "ぶどう", sending: "!recall")
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.kind, .codex, "戻り先より後に選んだ、次のターンのモデルは残らない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "fake-small")
    assertMemory(of: hub, has: ["りんご", "みかん"], lacks: ["ぶどう", "子の報告", "s2"])

    try rewind(hub, to: "みかん", sending: "!recall")
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .claude)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "fake-large")
    assertMemory(of: hub, has: ["りんご"], lacks: ["みかん"])

    try rewind(hub, to: "りんご", sending: "!recall")
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .claude)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "fake-small")
    assertMemory(of: hub, has: [], lacks: ["りんご", "みかん"])
  }

  func testAnUnfinishedRewindLeavesTheConversationAsItWas() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("connection.gate")
    let cases: [(expected: HarnessRewindFailure, arguments: [String])] = [
      (.notConnected, ["--reject-fork"]), (.cancelled, ["--new-session-gate", gate.path]),
    ]
    for (expected, arguments) in cases {
      let name = "\(expected)"
      FileManager.default.createFile(atPath: gate.path, contents: nil)
      let hub = try open(.claude, arguments)
      for word in ["りんご", "みかん"] { say(word, in: hub) }
      try FileManager.default.removeItem(at: gate)
      let entries = hub.entries(forSession: "s1")
      let saved = try store.loadConversation(id: hub.conversationId).sessions

      var failure: HarnessRewindFailure?
      let index = try XCTUnwrap(rewindPoint("みかん", in: hub)).entryIndex
      Task { @MainActor in
        do throws(HarnessRewindFailure) {
          try await hub.rewind(to: index, sending: "すもも")
        } catch { failure = error }
      }
      if expected == .cancelled {
        pumpMain(until: { hub.rootSession.isReplacingConnection }, name)
        hub.interrupt()
      }
      pumpMain(until: { failure != nil }, timeout: Support.timeout, name)

      XCTAssertEqual(failure, expected, name)
      XCTAssertEqual(hub.entries(forSession: "s1"), entries, name)
      XCTAssertEqual(try store.loadConversation(id: hub.conversationId).sessions, saved, name)
      send("!recall", in: hub)
      assertMemory(of: hub, has: ["りんご", "みかん"], lacks: ["すもも"], name)
    }
  }

  func testRewindingTheFirstUtteranceRenamesOnlyAnAutomaticTitle() throws {
    for (given, expected) in [(nil, "すもも"), ("自分で付けた題名", "自分で付けた題名")] {
      let hub = try open(.claude)
      send("りんご", in: hub)
      XCTAssertEqual(hub.title, "りんご", "前提: 最初の発話から題名が付く")
      if let given { hub.updateTitle(given) }

      try rewind(hub, to: "りんご", sending: "すもも")

      XCTAssertEqual(hub.title, expected)
    }
  }
}

extension HarnessRewindTests {
  func open(_ kind: HarnessAgentKind, _ arguments: [String] = []) throws -> HarnessHub {
    let launcher = try launcher(arguments)
    return try Support.awaitMain { [registry, provider] in
      try await registry!.openNew(
        Support.makeOptions(kind: kind, launcher: launcher, contextProvider: provider))
    }
  }

  func reopen(_ hub: HarnessHub) throws -> HarnessHub {
    let launcher = try launcher()
    return try Support.awaitMain { [registry, provider, id = hub.conversationId] in
      await registry!.shutdown(conversationId: id)
      return try await registry!.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(launcher: launcher, contextProvider: provider))
    }
  }

  func launcher(_ arguments: [String] = []) throws -> HarnessAdapterLauncher {
    let memory = TestScratch.caseDir.appendingPathComponent("agent-memory")
    try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
    return Support.fakeLauncher(
      defaultArgs: ["--context-positions", "--session-memory", memory.path] + arguments)
  }

  func say(_ word: String, in hub: HarnessHub) {
    send("\(word)\n!say はい", in: hub)
  }

  func send(_ text: String, in hub: HarnessHub) {
    let count = Support.outcomeCount(in: hub)
    hub.submitHuman(text)
    Support.waitForOutcomes(in: hub, atLeast: count + 1)
  }

  func awaitRest(of hub: HarnessHub) {
    pumpMain(until: { hub.canRewind }, timeout: Support.timeout, "子の報告まで済む")
  }

  func startChild(_ prompt: String) throws -> String {
    try Support.toolLine("Agent", ["agent": "worker", "prompt": prompt])
  }

  func resumeChild(_ id: String, _ prompt: String) throws -> String {
    try Support.toolLine("Agent", ["resume": id, "prompt": prompt])
  }

  func rewindPoint(_ word: String, in hub: HarnessHub) -> HarnessRewindPoint? {
    HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).last { $0.text.contains(word) }
  }

  func rewind(
    _ hub: HarnessHub, to word: String, sending text: String, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let index = try XCTUnwrap(rewindPoint(word, in: hub), file: file, line: line).entryIndex
    try Support.awaitMain(file: file, line: line) {
      try await hub.rewind(to: index, sending: text)
    }
    pumpMain(
      until: {
        hub.entries(forSession: "s1").dropFirst(index).contains {
          if case .outcome = $0 { true } else { false }
        } && !hub.hasRunningTurn
      }, timeout: Support.timeout, "送った発話への応答", file: file, line: line)
  }

  func utterances(in hub: HarnessHub) -> [String] {
    HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).map {
      String($0.text.prefix { $0 != "\n" })
    }
  }

  func lastMemory(of hub: HarnessHub, _ sessionId: String = "s1") -> String? {
    hub.entries(forSession: sessionId).reversed().lazy.compactMap { entry in
      if case .message(let text) = entry, text.hasPrefix("memory: ") { text } else { nil }
    }.first
  }

  func assertMemory(
    of hub: HarnessHub, _ sessionId: String = "s1", has known: [String], lacks unknown: [String],
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let memory = lastMemory(of: hub, sessionId) else {
      return XCTFail("エージェントが覚えていることを答えていない \(message)", file: file, line: line)
    }
    for word in known {
      XCTAssertTrue(
        memory.contains(word), "\(word) を覚えていない: \(memory) \(message)", file: file, line: line)
    }
    for word in unknown {
      XCTAssertFalse(
        memory.contains(word), "\(word) を覚えている: \(memory) \(message)", file: file, line: line)
    }
  }
}
