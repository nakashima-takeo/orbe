import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  @MainActor
  private final class ModelProbeControl {
    var requested: [HarnessAgentKind] = []
    var conditions: [HarnessModelProbeCondition] = []
    var fetched: Set<HarnessAgentKind> = []
    var outcome: HarnessModelProbeResult = .alreadyAvailable(nil, efforts: [:])
    var held: CheckedContinuation<Void, Never>?
    var holds = false

    func install(on hub: HarnessHub, models: [String]) {
      let workspace = hub.workspaceId
      let source: (HarnessAgentKind) -> HarnessProbeSource = { kind in
        HarnessProbeSource(
          kind: kind, workspaceId: workspace, customAdapterCommand: nil,
          globalGeneration: 0, workspaceGeneration: 0)
      }
      hub.probeSourceProvider = { source($0) }
      hub.agentModelOptionsProvider = { [unowned self] kind, _ in
        guard self.fetched.contains(kind) else { return .empty }
        return HarnessFallbackFixtures.cachedOptions(models)
      }
      hub.agentModelOptionsProbe = { [unowned self] kind, condition in
        if self.holds {
          await withCheckedContinuation { self.held = $0 }
        }
        self.requested.append(kind)
        self.conditions.append(condition)
        if self.outcome.failureReason == nil { self.fetched.insert(kind) }
        return HarnessModelProbeResponse(source: source(kind), result: self.outcome)
      }
    }
  }

  private func agentStartedEntries(_ hub: HarnessHub, _ sessionId: String = "s1")
    -> [HarnessAgentStartedEntry]
  {
    hub.entries(forSession: sessionId).compactMap {
      if case .agentStarted(let entry) = $0 { return entry }
      return nil
    }
  }

  private func agentRejections(_ hub: HarnessHub, _ sessionId: String = "s1")
    -> [(error: String, reason: HarnessToolRejectReason?)]
  {
    hub.entries(forSession: sessionId).compactMap {
      if case .toolRejected(tool: "Agent", let error, let reason) = $0 { return (error, reason) }
      return nil
    }
  }

  private func connectedEntry(_ hub: HarnessHub, _ sessionId: String) -> HarnessConnectedEntry? {
    hub.entries(forSession: sessionId).lazy.compactMap {
      if case .connected(let entry) = $0 { return entry }
      return nil
    }.first
  }

  func testAgentlessChildLaunchesWithoutAnyAgent() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say agentless-ok"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertNil(started.agent)
    XCTAssertNil(started.agentSource)
    XCTAssertEqual(started.childKind, .claude, "判定材料が無ければ呼び出し元の CLI を継承する")
    XCTAssertFalse(started.assigned)
    XCTAssertFalse(started.explicitlySpecified)
    XCTAssertFalse(started.autoFallbackDisabled)

    let connected = try XCTUnwrap(connectedEntry(hub, "s2"))
    XCTAssertNil(connected.agent)
    XCTAssertTrue(connected.tools.contains("Agent"))
    XCTAssertTrue(connected.tools.contains(HarnessMCPToolRegistry.listModelsToolName))

    let done = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.first {
        $0.kind == .childDone
      })
    XCTAssertEqual(HarnessMessages.extractLeadingSessionId(from: done.summary), "s2")
  }

  func testExplicitCliAndModelChildKeepsAutoFallbackAcrossDatabaseRoundTrip() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: "fake-small", store: store))
    }
    defer { Support.shutdown(hub) }
    Support.prioritize(hub)

    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["cli": "claude", "model": "fake-large", "prompt": "!say explicit"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertEqual(started.childKind, .claude)
    XCTAssertEqual(started.model, "fake-large")
    XCTAssertTrue(started.assigned)
    XCTAssertTrue(started.explicitlySpecified)
    XCTAssertFalse(started.autoFallbackDisabled)
    XCTAssertEqual(hub.sessionList.first { $0.id == "s2" }?.autoFallbackDisabled, false)

    let saved = try store.loadConversation(id: hub.conversationId)
    let child = try XCTUnwrap(saved.sessions.first { $0.id == "s2" })
    XCTAssertFalse(child.autoFallbackDisabled)
    XCTAssertNil(child.agent)
    let savedStarted = saved.sessions.first { $0.id == "s1" }?.entries.compactMap {
      if case .agentStarted(let entry) = $0 { return entry }
      return nil
    }
    XCTAssertEqual(savedStarted, [started])
  }

  func testUnusableSpecifiedTargetStartsPriorityCandidateAndTellsTheCaller() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.exhaust(.claude)
    world.install(on: hub)

    hub.submitHuman(
      try Support.toolLine(
        "Agent",
        [
          "cli": "claude", "model": "fake-large", "effort": "low", "prompt": "!say substituted",
        ]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    pumpMain(
      until: { Support.messages(in: hub, sessionId: "s2").contains("substituted") },
      timeout: Support.timeout, "優先順の候補で起動した子が応答する")

    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertEqual(started.childKind, .codex)
    XCTAssertEqual(started.model, "fake-small")
    XCTAssertFalse(started.explicitlySpecified)

    let response = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(response.contains("codex/fake-small"), "実際の起動先を伝える: \(response)")
    XCTAssertTrue(
      response.contains("claude/fake-large（effort: low）"), "使えなかった指定も伝える: \(response)")
  }

  func testExplicitModelOutsideOptionsIsRejectedWithCandidates() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "claude", "model": "no-such", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)

    let rejection = try XCTUnwrap(agentRejections(hub).first)
    XCTAssertTrue(rejection.error.contains("fake-large"), rejection.error)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
    XCTAssertTrue(agentStartedEntries(hub).isEmpty)
  }

  func testUncachedExplicitModelIsVerifiedByFetchAndFailsClosed() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }
    let control = ModelProbeControl()
    control.install(on: hub, models: ["fake-small", "fake-large"])
    control.outcome = .failed("取得できませんでした。")

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertEqual(control.requested, [.codex])
    XCTAssertEqual(control.conditions, [.modelsMissing])
    let rejection = try XCTUnwrap(agentRejections(hub).first)
    XCTAssertTrue(rejection.error.contains("取得できませんでした。"), rejection.error)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))

    control.outcome = .alreadyAvailable(nil, efforts: [:])
    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say y"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertEqual(started.childKind, .codex)
    XCTAssertEqual(started.model, "fake-large")
    XCTAssertTrue(started.explicitlySpecified)
  }

  func testInterruptDuringModelFetchDoesNotLaunch() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }
    let control = ModelProbeControl()
    control.holds = true
    control.install(on: hub, models: ["fake-large"])

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say x"]))
    pumpMain(until: { control.held != nil }, timeout: Support.timeout, "候補の取得が始まる")
    hub.interrupt()
    control.held?.resume()
    control.held = nil
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains { entry in
          if case .toolRejected(tool: "Agent", _, reason: .interrupted) = entry {
            true
          } else {
            false
          }
        }
      },
      timeout: Support.timeout,
      "中断による拒否が記録される"
    )

    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
    XCTAssertTrue(agentStartedEntries(hub).isEmpty)
  }

  func testAgentChildLaunchesAndResumesAgentlessGrandchild() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "lead", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let leadPrompt = [
      try Support.toolLine("Agent", ["prompt": "!say grandchild-ok"]),
      "!say lead-done",
    ].joined(separator: "\n")
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "lead", "prompt": leadPrompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    pumpMain(
      until: { Support.messages(in: hub, sessionId: "s3").contains("grandchild-ok") },
      timeout: Support.timeout, "エージェント指定なしの孫が応答する")

    XCTAssertTrue(agentRejections(hub, "s2").isEmpty)
    let grandchild = try XCTUnwrap(hub.sessionList.first { $0.id == "s3" })
    XCTAssertEqual(grandchild.parentId, "s2")
    XCTAssertNil(grandchild.agentIdentity)

    pumpMain(
      until: {
        hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout, "エージェントありの子とエージェント指定なしの孫が休止する")
    let resumeGrandchild = try Support.toolLine(
      "Agent", ["resume": "s3", "prompt": "!say grandchild-again"])
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": resumeGrandchild]))
    pumpMain(
      until: { Support.messages(in: hub, sessionId: "s3").contains("grandchild-again") },
      timeout: Support.timeout, "エージェントありの子がエージェント指定なしの孫を継続する")
    XCTAssertTrue(agentRejections(hub, "s2").isEmpty)
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .agentResumed(child: "s3", _, _, _) = $0 { return true }
        return false
      })
  }

  func testDeepestNestingChildHasNoAgentTool() throws {
    XCTAssertEqual(HarnessSession.maxNestingDepth, 10)
    let provider = StubHarnessContextProvider()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    var prompt = "!say deepest"
    for _ in 1..<HarnessSession.maxNestingDepth {
      prompt = try Support.toolLine("Agent", ["prompt": prompt])
    }
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": prompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    for depth in 1...HarnessSession.maxNestingDepth {
      XCTAssertEqual(
        hub.sessionList.first { $0.id == "s\(depth + 1)" }?.parentId, "s\(depth)",
        "深さ \(depth) の親子関係")
    }
    let penultimateTools = try XCTUnwrap(connectedEntry(hub, "s10")).tools
    XCTAssertTrue(penultimateTools.contains("Agent"), "深さ 9 は子を起動できる")
    let deepestTools = try XCTUnwrap(connectedEntry(hub, "s11")).tools
    XCTAssertFalse(deepestTools.contains("Agent"))
    XCTAssertFalse(deepestTools.contains(HarnessMCPToolRegistry.listModelsToolName))
    XCTAssertEqual(provider.composedSessions.last, .child(agent: nil, canSpawnAgent: false))
    XCTAssertEqual(
      provider.composedSessions.filter { $0 == .child(agent: nil, canSpawnAgent: true) }.count, 9)
  }

  func testAgentlessChildResumesAfterReopen() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(store: store))
    }
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say first"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(store: store))
    }
    let before = Support.outcomeCount(in: resumed)
    let childEntryCount = resumed.entries(forSession: "s2").count
    resumed.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say second"]))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: before + 2)

    XCTAssertTrue(agentRejections(resumed).isEmpty)
    XCTAssertTrue(
      resumed.entries(forSession: "s1").contains(
        .agentResumed(
          child: "s2", childKind: .claude, group: nil, childEntryCount: childEntryCount)))
    XCTAssertTrue(Support.messages(in: resumed, sessionId: "s2").contains("second"))
  }

  func testAgentModelProbeConvergesWhenProbeSourceIsMissingOrRepeatedlyInvalidated() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }

    var calls = 0
    hub.agentModelOptionsProvider = { _, _ in .empty }
    hub.agentModelOptionsProbe = { kind, _ in
      calls += 1
      return HarnessModelProbeResponse(
        source: HarnessProbeSource(kind: kind, customAdapterCommand: "cmd-\(calls)"),
        result: .invalidated)
    }

    hub.probeSourceProvider = nil
    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["cli": "agy", "model": "gemini-x", "effort": "low", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(
      agentRejections(hub).last?.error,
      HarnessMessages.agentExplicitModelOptionsUnavailableError(
        kind: .agy, requested: "gemini-x", reason: HarnessMessages.listModelsUnavailableError))

    calls = 0
    hub.probeSourceProvider = { kind in
      HarnessProbeSource(kind: kind, customAdapterCommand: "current-\(calls)")
    }
    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["cli": "agy", "model": "gemini-x", "effort": "low", "prompt": "!say y"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(calls, HarnessFallbackResolver.maxInvalidatedModelProbeRetries + 1)
    XCTAssertEqual(
      agentRejections(hub).last?.error,
      HarnessMessages.agentExplicitModelOptionsUnavailableError(
        kind: .agy, requested: "gemini-x", reason: HarnessMessages.modelProbeCancelled))
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
  }
}
