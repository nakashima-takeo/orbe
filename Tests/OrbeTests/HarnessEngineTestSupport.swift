import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

struct TrustingContextProvider: HarnessContextProvider, Sendable {
  private let base = HarnessEmptyContextProvider()

  nonisolated init() {}

  func isTrusted(_ target: HarnessRepositoryTarget) -> Bool { true }

  func resolveSkill(name: String) -> HarnessSkillResolution { base.resolveSkill(name: name) }

  func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution {
    base.resolveAgentForStart(name: name, skillName: skillName)
  }

  func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution {
    base.resolveAgentForResume(agent)
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    base.composeSystemPrompt(kind: kind, session: session)
  }
}

final class StubHarnessContextProvider: HarnessContextProvider {
  var trustsFolder = true
  var skills: [String: HarnessSkillDefinition] = [:]
  var agentsByIdentity: [HarnessAgentIdentity: HarnessAgentDefinition] = [:]
  var preferredStartAgent: [String: HarnessAgentIdentity] = [:]
  var systemPromptPrefix = ""
  var mcpServers = HarnessResolvedMCPServers.empty
  var hookSource = HarnessHookResolutionSource.none
  private(set) var composedSessions: [HarnessPromptSessionContext] = []
  private(set) var mcpSearchPaths: [String?] = []

  func registerAgent(_ agent: HarnessAgentDefinition, asPreferredStart: Bool = true) {
    agentsByIdentity[agent.identity] = agent
    if asPreferredStart {
      preferredStartAgent[agent.name] = agent.identity
    }
  }

  func removeAgent(_ identity: HarnessAgentIdentity) {
    agentsByIdentity.removeValue(forKey: identity)
    if preferredStartAgent[identity.name] == identity {
      preferredStartAgent.removeValue(forKey: identity.name)
    }
  }

  func isTrusted(_ target: HarnessRepositoryTarget) -> Bool { trustsFolder }

  func resolveSkill(name: String) -> HarnessSkillResolution {
    guard let skill = skills[name] else {
      return .unavailable(reason: "スキル \(name) がありません。")
    }
    return .available(skill)
  }

  func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution {
    guard let identity = preferredStartAgent[name], let agent = agentsByIdentity[identity] else {
      return .agentUnavailable(reason: "エージェント \(name) がありません。")
    }
    guard let skillName else {
      return .available(agent: agent, skill: nil)
    }
    guard let skill = skills[skillName] else {
      return .skillUnavailable(reason: "スキル \(skillName) がありません。")
    }
    return .available(agent: agent, skill: skill)
  }

  func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution {
    guard let definition = agentsByIdentity[agent] else {
      return .unavailable(reason: "エージェント \(agent.name)（\(agent.source.rawValue)）は無効です。")
    }
    return .available(definition)
  }

  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers {
    mcpSearchPaths.append(searchPATH)
    return mcpServers
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    composedSessions.append(session)
    let base = session.agentDefinition?.instructions ?? ""
    if systemPromptPrefix.isEmpty { return base }
    return base.isEmpty ? systemPromptPrefix : "\(systemPromptPrefix)\n\(base)"
  }

  func captureHookResolutionSource() -> HarnessHookResolutionSource {
    hookSource
  }
}

@MainActor
enum HarnessEngineTestSupport {
  nonisolated static let timeout: TimeInterval = 15
  nonisolated static let defaultWorkspaceId = UUID(
    uuidString: "22222222-2222-4222-8222-222222222222"
  )!

  static func awaitMain<T>(
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ operation: @escaping @MainActor () async throws -> T
  ) throws -> T {
    var result: Result<T, Error>?
    let task = Task { @MainActor in
      do {
        result = .success(try await operation())
      } catch {
        result = .failure(error)
      }
    }
    let finished = waitUntil(timeout) { result != nil }
    if !finished {
      task.cancel()
      XCTFail("非同期処理が \(timeout) 秒以内に完了しなかった", file: file, line: line)
      throw CancellationError()
    }
    return try XCTUnwrap(result, file: file, line: line).get()
  }

  static func awaitMainVoid(
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ operation: @escaping @MainActor () async -> Void
  ) {
    _ = try? awaitMain(timeout: timeout, file: file, line: line) {
      await operation()
      return true
    }
  }

  static func fakeLauncher(
    argsByKind: [HarnessAgentKind: [String]] = [:],
    defaultArgs: [String] = []
  ) -> HarnessAdapterLauncher {
    { kind in fakeCommand(kind, arguments: argsByKind[kind] ?? defaultArgs) }
  }

  static func fakeCommand(_ kind: HarnessAgentKind, arguments: [String] = [])
    -> HarnessAdapterCommand
  {
    HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: ["--cli-style", kind.rawValue] + arguments,
      environment: ["PATH": "/usr/bin:/bin"],
      agyLaunch: kind == .agy
        ? .init(executable: .init(HarnessTestSupport.fakeACPPath), probePrefix: []) : nil)
  }

  static func makeOptions(
    conversationId: String? = nil,
    cwd: String? = nil,
    workspaceId: UUID = defaultWorkspaceId,
    workspaceRootPath: String? = nil,
    kind: HarnessAgentKind = .claude,
    model: String? = nil,
    initialModelMode: HarnessACPInitialModelMode = .required,
    effort: HarnessEffortChoice? = nil,
    origin: HarnessConversationOrigin = .manual,
    agent: HarnessAgentDefinition? = nil,
    autoFallbackDisabled: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    launcher: HarnessAdapterLauncher? = nil,
    contextProvider: HarnessContextProvider = TrustingContextProvider(),
    store: HarnessConversationStore? = nil,
    processTiming: HarnessProcess.Timing = HarnessTestSupport.shortTiming,
    cancelGrace: TimeInterval = 0.2,
    onModelChoiceUpdated: HarnessModelChoiceObserver? = nil,
    onFatal: ((String) -> Void)? = nil,
    owner: HarnessConversationOwner = .tab,
    processRecorder: HarnessProcessRecorder? = nil
  ) -> HarnessHubOptions {
    HarnessHubOptions(
      conversationId: conversationId,
      cwd: cwd ?? TestScratch.caseDir.path,
      workspaceId: workspaceId,
      workspaceRootPath: workspaceRootPath,
      kind: kind,
      model: model,
      initialModelMode: initialModelMode,
      effort: effort,
      origin: origin,
      agent: agent,
      autoFallbackDisabled: autoFallbackDisabled,
      approvalPolicy: approvalPolicy,
      adapterLauncher: launcher ?? fakeLauncher(),
      contextProvider: contextProvider,
      store: store,
      relayBinaryPath: HarnessTestSupport.orbeMcpPath,
      processTiming: processTiming,
      cancelGrace: cancelGrace,
      onModelChoiceUpdated: onModelChoiceUpdated,
      onFatal: onFatal,
      owner: owner,
      processRecorder: processRecorder
    )
  }

  static func makeResumeOptions(
    model: String? = nil,
    launcher: HarnessAdapterLauncher? = nil,
    contextProvider: HarnessContextProvider = TrustingContextProvider(),
    store: HarnessConversationStore? = nil,
    processTiming: HarnessProcess.Timing = HarnessTestSupport.shortTiming,
    cancelGrace: TimeInterval = 0.2,
    onModelChoiceUpdated: HarnessModelChoiceObserver? = nil,
    onFatal: ((String) -> Void)? = nil,
    owner: HarnessConversationOwner = .tab,
    processRecorder: HarnessProcessRecorder? = nil
  ) -> HarnessHubResumeOptions {
    HarnessHubResumeOptions(
      model: model,
      adapterLauncher: launcher ?? fakeLauncher(),
      contextProvider: contextProvider,
      store: store,
      relayBinaryPath: HarnessTestSupport.orbeMcpPath,
      processTiming: processTiming,
      cancelGrace: cancelGrace,
      onModelChoiceUpdated: onModelChoiceUpdated,
      onFatal: onFatal,
      owner: owner,
      processRecorder: processRecorder
    )
  }

  static func trust(_ folder: String, in configStore: HarnessConfigStore) throws {
    try configStore.setRepositoryTrust(
      scope: XCTUnwrap(HarnessRepositoryTarget.resolve(path: folder)).scope)
  }

  static func prioritize(_ hub: HarnessHub, _ chain: HarnessFallbackCandidate...) {
    let context = launchContext(chain: chain)
    hub.fallbackLaunchContextProvider = { context }
  }

  static func prioritize(_ registry: HarnessHubRegistry, _ chain: HarnessFallbackCandidate...) {
    let context = launchContext(chain: chain)
    registry.fallbackLaunchContextProvider = { _, _ in context }
  }

  static func launchContext(
    chain: [HarnessFallbackCandidate] = [], lastManualModels: [HarnessAgentKind: String] = [:]
  ) -> HarnessFallbackLaunchContext {
    var state = HarnessFallbackConfigState()
    state.globalChain = chain
    state.lastManualCLIModels = lastManualModels
    return HarnessFallbackLaunchContext(
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil, fallback: state),
      policy: HarnessFallbackPolicyContext(
        threshold: .limitOnly, overagePolicy: .never, reservedPools: [], quotasByKind: [:],
        adapterStatuses: nil, modelHints: .empty, now: Date()))
  }

  nonisolated static func fake(
    _ kind: HarnessAgentKind, _ model: String = "fake-small"
  ) -> HarnessFallbackCandidate {
    HarnessFallbackCandidate(kind: kind, model: model)
  }

  static func toolLine(_ name: String, _ payload: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    let json = try XCTUnwrap(String(bytes: data, encoding: .utf8))
    return "!tool \(name) \(json)"
  }

  static func outcomeCount(in hub: HarnessHub, sessionId: String = "s1") -> Int {
    hub.entries(forSession: sessionId).reduce(into: 0) { count, entry in
      if case .outcome = entry { count += 1 }
    }
  }

  static func waitForOutcomes(
    in hub: HarnessHub,
    sessionId: String = "s1",
    atLeast expected: Int,
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    pumpMain(
      until: { outcomeCount(in: hub, sessionId: sessionId) >= expected },
      timeout: timeout,
      "\(sessionId) の outcome が \(expected) 件以上",
      file: file,
      line: line
    )
  }

  static func waitForPermission(
    in hub: HarnessHub,
    title: String,
    sessionId: String? = nil,
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> HarnessInquiry {
    pumpMain(
      until: {
        hub.inquiries.contains {
          if let sessionId, $0.sessionId != sessionId { return false }
          if case .permission(let info) = $0.kind { return info.title == title }
          return false
        }
      },
      timeout: timeout,
      "許可要求 \(title) の到着",
      file: file,
      line: line
    )
    return try XCTUnwrap(
      hub.inquiries.first {
        if let sessionId, $0.sessionId != sessionId { return false }
        if case .permission(let info) = $0.kind { return info.title == title }
        return false
      },
      file: file,
      line: line
    )
  }

  static func messages(in hub: HarnessHub, sessionId: String) -> String {
    hub.entries(forSession: sessionId).compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }.joined()
  }

  static func deliveredItems(in hub: HarnessHub, sessionId: String) -> [[HarnessDeliveredItem]] {
    hub.entries(forSession: sessionId).compactMap { entry -> [HarnessDeliveredItem]? in
      if case .delivered(let items, _) = entry { return items }
      return nil
    }
  }

  static func shutdown(_ hub: HarnessHub) {
    awaitMainVoid { await hub.shutdown() }
  }

  static func shutdownAll(_ registry: HarnessHubRegistry) {
    awaitMainVoid { await registry.shutdownAll() }
  }

  static func stageBundledOrbeMcp() throws {
    let binDir = try XCTUnwrap(BundledResources.root).appendingPathComponent(
      "bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let dst = binDir.appendingPathComponent("orbe-mcp")
    if !FileManager.default.fileExists(atPath: dst.path) {
      try FileManager.default.createSymbolicLink(
        atPath: dst.path, withDestinationPath: HarnessTestSupport.orbeMcpPath)
    }
  }
}

struct HarnessPromptLog {
  private let path: String

  init(name: String = "prompts.jsonl") {
    path = TestScratch.caseDir.appendingPathComponent(name).path
  }

  var launchArguments: [String] { ["--dump-prompts", path] }

  var texts: [String] { values("text") }
  var models: [String] { values("model") }

  private func values(_ key: String) -> [String] {
    let data = FileManager.default.contents(atPath: path) ?? Data()
    return data.split(separator: 0x0A).compactMap {
      HarnessJSONValue.parse(line: Data($0))?[key]?.stringValue
    }
  }
}

extension HarnessHub {
  func handoffRoot(to targetKind: HarnessAgentKind) async -> HarnessParentHandoffResult {
    await handoffRoot(to: targetKind, model: .cliDefault, origin: .manual)
  }
}
