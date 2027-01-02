import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private enum CommandChange: CaseIterable {
    case unchanged
    case whileDisconnected
    case duringLaunch
  }

  func testDisconnectedChildResumesOnlyAtTheOriginalAgyTarget() throws {
    let requests = HarnessRequestLog()
    let other = TestScratch.caseDir.appendingPathComponent("other.jsonl")
    let original = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: requests.launchArguments)(.agy)
    }
    let replacement = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: ["--dump-requests", other.path])(.agy)
    }
    for change in CommandChange.allCases {
      requests.clear()
      var current = original
      var launches = 0
      let (hub, world) = try startHub(
        kind: .codex, chain: [Support.fake(.agy)],
        launcher: { kind in
          guard kind == .agy else { return try await Support.fakeLauncher()(kind) }
          launches += 1
          if launches == 2, change == .duringLaunch { current = replacement }
          return current
        })
      defer { Support.shutdown(hub) }
      hub.recoveryServices.agyAdapterCommand = { current }
      let interrupted = "!say 途中の回答\n!prompt-error -32003 {}"
      hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": interrupted]))
      pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "子の回復待ち")
      let saved = try XCTUnwrap(hub.sessionSnapshot(id: "s2")?.agentSessionId)
      XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 1)
      XCTAssertTrue(Probe.outcomes(hub, "s2").isEmpty)
      try XCTUnwrap(hub.sessionById["s2"]?.connection).terminateSignalSync()
      pumpMain(until: { Probe.entries(hub, "s2").contains(.released(exited: true)) }, "子の接続終了")
      XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
      if change == .whileDisconnected { current = replacement }
      world.recover(.agy)
      world.fireLatestTimer()
      Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)

      let resumed = change == .unchanged
      XCTAssertEqual(launches, change == .whileDisconnected ? 1 : 2)
      XCTAssertFalse(Probe.isWaitingRecovery(hub, "s2"))
      XCTAssertTrue(world.pendingTimers.isEmpty)
      let resumes = requests.all.filter { $0["method"] == .string("session/resume") }
      XCTAssertEqual(
        resumes.compactMap { $0["params"]?["sessionId"]?.stringValue }, resumed ? [saved] : [])
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, resumed ? 2 : 1)
      XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
      let outcome = try XCTUnwrap(Probe.outcomes(hub, "s2").last)
      switch outcome {
      case .completed: XCTAssertTrue(resumed)
      case .failed: XCTAssertFalse(resumed)
      default: XCTFail("\(outcome)")
      }
    }
  }

  func testDormantChildResumesOnlyAtItsConnectedAgyTargetAfterRecovery() throws {
    let requests = HarnessRequestLog()
    let original = try Support.awaitMain {
      try await Support.fakeLauncher(defaultArgs: requests.launchArguments)(.agy)
    }
    for change in CommandChange.allCases {
      let other = TestScratch.caseDir.appendingPathComponent("other-\(change).jsonl")
      let replacement = try Support.awaitMain {
        try await Support.fakeLauncher(defaultArgs: ["--dump-requests", other.path])(.agy)
      }
      requests.clear()
      var current = original
      var launches = 0
      let (hub, world) = try startHub(
        kind: .codex, chain: [Support.fake(.agy)],
        launcher: { kind in
          guard kind == .agy else { return try await Support.fakeLauncher()(kind) }
          launches += 1
          if launches == 2, change == .duringLaunch { current = replacement }
          return current
        })
      defer { Support.shutdown(hub) }
      hub.recoveryServices.agyAdapterCommand = { current }
      hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 初回"]))
      Support.waitForOutcomes(in: hub, atLeast: 2)
      pumpMain(until: { Probe.entries(hub, "s2").contains(.released(exited: false)) }, "子の休止")
      let saved = try XCTUnwrap(hub.sessionSnapshot(id: "s2")?.agentSessionId)
      world.exhaust(.agy)
      hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
      pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "休止した子の回復待ち")
      XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 1)
      if change == .whileDisconnected { current = replacement }
      world.recover(.agy)
      world.fireLatestTimer()
      Support.waitForOutcomes(in: hub, atLeast: 4)

      let resumed = change == .unchanged
      XCTAssertFalse(Probe.isWaitingRecovery(hub, "s2"))
      let resumes = requests.all.filter { $0["method"] == .string("session/resume") }
      XCTAssertEqual(
        resumes.compactMap { $0["params"]?["sessionId"]?.stringValue }, resumed ? [saved] : [])
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, resumed ? 2 : 1)
      XCTAssertEqual(Probe.deliveredCount(hub, "s2"), resumed ? 2 : 1)
      XCTAssertEqual(launches, change == .whileDisconnected ? 1 : 2)
      XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }
  }

  func testRestoredChildResumesAtTheConfiguredAgyAfterRecovery() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let original = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(kind: .codex, model: "fake-small", store: store))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.install(on: original)
    original.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 初回"]))
    Support.waitForOutcomes(in: original, atLeast: 2)
    let saved = try XCTUnwrap(original.sessionSnapshot(id: "s2")?.agentSessionId)
    Support.shutdownAll(registry)
    let previous = HarnessPromptLog(name: "previous")
    let next = HarnessRequestLog()
    var current = Support.fakeCommand(.agy, arguments: previous.launchArguments)
    let hub = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: original.conversationId,
        options: Support.makeResumeOptions(
          launcher: { kind in
            kind == .agy ? current : Support.fakeCommand(kind)
          }, store: store))
    }
    world.install(on: hub)
    hub.recoveryServices.agyAdapterCommand = { current }
    world.exhaust(.agy)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "復元した子の回復待ち")
    current = Support.fakeCommand(.agy, arguments: next.launchArguments)
    world.recover(.agy)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 2)
    let requests = next.all.filter {
      ["session/resume", "session/prompt"].contains($0["method"]?.stringValue ?? "")
    }
    XCTAssertEqual(
      requests.compactMap { $0["method"]?.stringValue }, ["session/resume", "session/prompt"])
    XCTAssertEqual(requests.compactMap { $0["params"]?["sessionId"]?.stringValue }, [saved, saved])
    XCTAssertEqual(
      requests.last?["params"]?["prompt"]?.arrayValue?.first?["text"], .string("!say 再開"))
    XCTAssertTrue(previous.texts.isEmpty)
  }

  func testAdditionalInputKeepsTheUndeliveredAgyTargetCheck() throws {
    for (matches, addsInput) in [(true, false), (true, true), (false, false), (false, true)] {
      let agyLog = HarnessRequestLog()
      agyLog.clear()
      let codexLog = HarnessPromptLog()
      let earlier = codexLog.texts.count
      let (hub, world) = try startHub(
        kind: .agy, chain: [Support.fake(.agy), Support.fake(.codex)],
        launcher: Support.fakeLauncher(argsByKind: [
          .agy: agyLog.launchArguments, .codex: codexLog.launchArguments,
        ]))
      defer { Support.shutdown(hub) }
      let agy = HarnessAgyConnectionWorld(
        connected: Support.fakeCommand(.agy, arguments: agyLog.launchArguments), world: world)
      agy.install(on: hub)
      agy.load(100)
      world.exhaust(.codex)
      let input = "!say 最初の依頼"
      let next = "!say 追加入力"
      hub.submitHuman(input)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
      if !matches { agy.changeCommand() }
      agy.load(10)
      if addsInput {
        hub.submitHuman(next)
      } else {
        world.fireLatestTimer()
      }
      pumpMain(
        until: { !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty }, "配信結果または回復確認の再予約")
      XCTAssertEqual(Probe.isWaitingRecovery(hub), !matches)
      XCTAssertEqual(agyLog.sent.filter { $0 == "session/prompt" }.count, matches ? 1 : 0)
      XCTAssertEqual(codexLog.texts.count, earlier)
      if !matches {
        XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), addsInput ? [input, next] : [input])
        world.recover(.codex)
        world.fireLatestTimer()
        Support.waitForOutcomes(in: hub, atLeast: 1)
      }
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, matches ? .agy : .codex)
      XCTAssertEqual(agyLog.sent.filter { $0 == "session/prompt" }.count, matches ? 1 : 0)
      XCTAssertEqual(codexLog.texts.count - earlier, matches ? 0 : 1)
      let requests = agyLog.all.filter { $0["method"] == .string("session/prompt") }
      let prompts =
        requests.flatMap { $0["params"]?["prompt"]?.arrayValue ?? [] }
        .compactMap { $0["text"]?.stringValue } + codexLog.texts.dropFirst(earlier)
      XCTAssertEqual(prompts.count, 1)
      let inputs = prompts.flatMap { $0.components(separatedBy: "\n") }.filter {
        $0.split(separator: " ", maxSplits: 1).first == "!say"
      }
      XCTAssertEqual(inputs, addsInput ? [input, next] : [input])
      XCTAssertEqual(Probe.outcomes(hub).count, 1)
      XCTAssertTrue(hub.queuedHumanInputs.isEmpty)
      XCTAssertTrue(world.pendingTimers.isEmpty)
    }
  }

  func testAdditionalInputPrefersTheRecoveredPlanToTheCurrentOverage() throws {
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.agy)])
    defer { Support.shutdown(hub) }
    let command = try Support.awaitMain { try await Support.fakeLauncher()(.agy) }
    let agy = HarnessAgyConnectionWorld(connected: command, world: world)
    agy.install(on: hub)
    hub.submitHuman("!say 準備")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.overagePolicy = .afterPlan
    world.exhaust(.codex)
    agy.load(100)
    hub.submitHuman("!say 最初の依頼")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    world.quotas[.codex] = HarnessFallbackFixtures.quota(
      .codex, pools: try XCTUnwrap(world.quotas[.codex]?.pools),
      overage: HarnessFallbackFixtures.overage(.codex, availability: .available))
    agy.load(10)
    hub.submitHuman("!say 追加入力")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.agy])
    XCTAssertTrue(hub.queuedHumanInputs.isEmpty)
  }
}

extension HarnessAutoFallbackEngineTests {
  func testUnprobeableAgyChildOnlyResumesAtTheOriginalSymlinkDestination() throws {
    let root = TestScratch.caseDir
    let link = root.appendingPathComponent("agy")
    let log = HarnessRequestLog()
    let script =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ") + "\n"
    let original = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "original", body: script)
    let replacement = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "replacement", body: script)
    let bin = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for custom in [
      "PATH=./bin:/usr/bin env PROFILE=work agy acp", "env PATH=./bin:/usr/bin agy acp",
    ] {
      try checkResume(
        custom: custom, link: bin.appendingPathComponent("agy"), original: original,
        replacement: replacement, log: log)
    }
    let path = ShellWord.quoted(link.path)
    for custom in [
      #"\#(path) acp --log-file "$PWD/agy.log""#, "PATH=$HOME/bin:$PATH \(path) acp",
      "PATH=./missing:.:/usr/bin agy acp", "env PATH=.:/usr/bin agy acp",
      #""$PWD/agy" acp"#, #"PROFILE="$PWD" ./agy acp"#,
      #"PROFILE="$PWD" agy acp"#, #"PROFILE="$PWD" PATH=\#(ShellWord.quoted(root.path)) agy acp"#,
      #"env PROFILE="$PWD" agy acp"#, "HOME=./profile \(ShellWord.quoted(link.path)) acp",
      "env HOME=./profile \(ShellWord.quoted(link.path)) acp",
    ] {
      try checkResume(
        custom: custom, link: link, original: original, replacement: replacement,
        log: log)
    }
  }

  private func checkResume(
    custom: String, link: URL, original: URL, replacement: URL,
    log: HarnessRequestLog
  ) throws {
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": TestScratch.caseDir.path])
    let path =
      custom.hasPrefix("PATH=") || custom.contains(" PATH=")
      ? "/usr/bin" : "\(link.deletingLastPathComponent().path):/usr/bin"
    for changed in [false, true] {
      log.clear()
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
      defer { try? FileManager.default.removeItem(at: link) }
      let (hub, world) = try startHub(
        kind: .codex, chain: [Support.fake(.agy)],
        launcher: { kind in
          guard kind == .agy else { return try await Support.fakeLauncher()(kind) }
          return try resolver.resolveCommand(for: kind, customCommand: custom, path: path)
        })
      defer { Support.shutdown(hub) }
      hub.recoveryServices.agyAdapterCommand = {
        try? resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
      }
      hub.submitHuman(try Support.toolLine("Agent", ["cli": "agy", "prompt": "!say 初回"]))
      Support.waitForOutcomes(in: hub, atLeast: 2)
      pumpMain(until: { Probe.entries(hub, "s2").contains(.released(exited: false)) }, "子の休止")
      let saved = try XCTUnwrap(hub.sessionSnapshot(id: "s2")?.agentSessionId)
      world.exhaust(.agy)
      hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開"]))
      pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "子の回復待ち")
      if changed {
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: replacement)
      }
      world.recover(.agy)
      world.fireLatestTimer()
      Support.waitForOutcomes(in: hub, atLeast: 4)
      let resumes = log.all.filter { $0["method"] == .string("session/resume") }
      XCTAssertEqual(
        resumes.compactMap { $0["params"]?["sessionId"]?.stringValue }, changed ? [] : [saved])
      XCTAssertEqual(log.sent.filter { $0 == "session/prompt" }.count, changed ? 1 : 2)
    }
  }
}
