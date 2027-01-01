import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

struct HarnessRequestLog {
  private var path: String {
    TestScratch.caseDir.appendingPathComponent("requests.jsonl").path
  }

  var launchArguments: [String] { ["--dump-requests", path] }

  var all: [HarnessJSONValue] {
    let data = FileManager.default.contents(atPath: path) ?? Data()
    return data.split(separator: 0x0A).compactMap { HarnessJSONValue.parse(line: Data($0)) }
  }

  var sent: [String] {
    all.compactMap { request in
      guard let method = request["method"]?.stringValue else { return nil }
      guard method == "session/set_config_option" else { return method }
      let params = request["params"]
      return "\(params?["configId"]?.stringValue ?? "")=\(params?["value"]?.stringValue ?? "")"
    }
  }

  func clear() {
    try? FileManager.default.removeItem(atPath: path)
  }
}

@MainActor
class HarnessEffortTestCase: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  nonisolated static let small = "fake-small"
  nonisolated static let large = "fake-large"
  nonisolated static let cliSetting = "high"
  nonisolated static let bothModels = """
    {"fake-small":{"values":["low","medium","high","xhigh"],"recommended":"medium"},\
    "fake-large":{"values":["low","medium","high"],"recommended":"medium"}}
    """
  nonisolated static let onlySmall = #"{"fake-small":{"values":["low","medium","high"]}}"#

  let requests = HarnessRequestLog()
  private(set) var runtime: HarnessRuntime!

  override func setUpWithError() throws {
    try super.setUpWithError()
    runtime = HarnessRuntime.open(for: .absentOrEmpty)
  }

  override func tearDownWithError() throws {
    closeApp()
    try super.tearDownWithError()
  }

  private func closeApp() {
    Support.shutdownAll(runtime.hubRegistry)
    runtime.finalizeForTermination()
  }

  func restartApp() {
    closeApp()
    runtime = HarnessRuntime.open(for: .absentOrEmpty)
    requests.clear()
  }

  func launcher(
    _ arguments: [String] = [], efforts: String = bothModels
  ) -> HarnessAdapterLauncher {
    Support.fakeLauncher(
      defaultArgs: requests.launchArguments
        + ["--efforts-json", efforts, "--cli-effort", Self.cliSetting] + arguments)
  }

  func setDefault(
    _ effort: String?, _ kind: HarnessAgentKind = .claude, model: String = small
  ) throws {
    try runtime.configStore.setDefaultEffort(effort, kind: kind, model: model)
  }

  func openConversation(
    _ kind: HarnessAgentKind = .claude, model: String? = nil,
    modelMode: HarnessACPInitialModelMode = .required, effort: String? = nil,
    requiredEffort: String? = nil,
    launcher: HarnessAdapterLauncher? = nil, onFatal: ((String) -> Void)? = nil
  ) throws -> HarnessHub {
    let choice =
      requiredEffort.map {
        HarnessEffortChoice(kind: kind, model: model ?? Self.small, effort: $0, isRequired: true)
      }
      ?? effort.map { HarnessEffortChoice(kind: kind, model: Self.small, effort: $0) }
    return try Support.awaitMain { [runtime, launcher = launcher ?? self.launcher()] in
      try await runtime!.hubRegistry.openNew(
        Support.makeOptions(
          kind: kind, model: model, initialModelMode: modelMode, effort: choice,
          launcher: launcher, onFatal: onFatal))
    }
  }

  func reopen(
    _ conversationId: String, launcher: HarnessAdapterLauncher? = nil
  ) throws -> HarnessHub {
    try Support.awaitMain { [runtime, launcher = launcher ?? self.launcher()] in
      try await runtime!.hubRegistry.openResumed(
        conversationId: conversationId,
        options: Support.makeResumeOptions(launcher: launcher))
    }
  }

  func runTurn(in hub: HarnessHub, _ text: String = "!say x") {
    let count = Support.outcomeCount(in: hub)
    hub.submitHuman(text)
    Support.waitForOutcomes(in: hub, atLeast: count + 1)
  }

  func whileRunningTurn(in hub: HarnessHub, _ body: () throws -> Void) throws {
    let count = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission wait")
    let inquiry = try Support.waitForPermission(in: hub, title: "wait")
    try body()
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: count + 1)
  }

  func select(
    _ effort: String, in hub: HarnessHub, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      try Support.awaitMain { await hub.setEffort(effort) }, .changed, file: file, line: line)
  }

  func switchModel(
    to model: String, in hub: HarnessHub, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      try Support.awaitMain { await hub.setModel(model, origin: .manual) }, .switched(model),
      file: file, line: line)
  }

  func usedEfforts(in hub: HarnessHub, sessionId: String = "s1") -> [String?] {
    hub.entries(forSession: sessionId).compactMap { entry in
      guard case .outcome(.completed(_, _, _, let meta)) = entry else { return nil }
      return .some(meta?.effort)
    }
  }

  func sentEfforts() -> [String] {
    let ids = ["effort", "reasoning_effort", "thought_level"]
    return requests.sent.filter { request in ids.contains { request.hasPrefix("\($0)=") } }
      .map { String($0.drop { $0 != "=" }.dropFirst()) }
  }

  func savedEffort(of hub: HarnessHub) throws -> String? {
    try savedModelAndEffort(of: hub)[1]
  }

  func savedModelAndEffort(of hub: HarnessHub) throws -> [String?] {
    let root = try runtime.conversationStore.loadConversation(id: hub.conversationId).sessions[0]
    return [root.model, root.effort]
  }
}

extension HarnessEffortCatalog {
  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    candidates[kind]?[model]
  }
}

extension HarnessModelProbeStore {
  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?? = nil,
    workspaceId: UUID? = nil,
    condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResult {
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    guard !isTerminating, let source = probeSourceProvider(kind, command, workspaceId) else {
      return .failed(HarnessMessages.modelProbeTerminating)
    }
    return await fetchModels(from: source, condition: condition).result
  }
}
