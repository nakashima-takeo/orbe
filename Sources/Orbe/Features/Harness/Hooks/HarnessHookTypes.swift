import Foundation

enum HarnessHookResolutionSource: Sendable {
  case live(
    config: HarnessConfigSnapshot, userRoot: URL, repositoryPath: String, workspaceId: UUID,
    pluginPackages: HarnessPluginPackageLease)
  case fixed([HarnessExtensionRuntimeHook])

  static let none = HarnessHookResolutionSource.fixed([])

  var isEmpty: Bool {
    if case .fixed(let hooks) = self { return hooks.isEmpty }
    return false
  }

  var pluginPackages: HarnessPluginPackageLease? {
    if case .live(_, _, _, _, let pluginPackages) = self { return pluginPackages }
    return nil
  }

  func resolve(_ event: HarnessHookEvent) -> [HarnessExtensionRuntimeHook] {
    switch self {
    case .fixed(let hooks):
      return hooks.filter { $0.event == event }
    case .live(let config, let userRoot, let repositoryPath, let workspaceId, _):
      let policy = { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) }
      guard
        HarnessExtensionCatalogLoader.hasAnyPotentialHooksManifest(
          userRoot: userRoot, repositoryPath: repositoryPath, policyForTarget: policy)
      else { return [] }
      return HarnessExtensionCatalogLoader.loadRuntime(
        userRoot: userRoot, repositoryPath: repositoryPath, policyForTarget: policy
      ).runtime.hooks(for: event)
    }
  }
}

struct HarnessHookSessionContext: Equatable, Sendable {
  let conversationId: String
  let sessionId: String
  let cwd: String
  let kind: HarnessAgentKind
  let isRoot: Bool
  let agent: String?
}

struct HarnessHookToolPayload: Equatable, Sendable {
  let toolUseId: String
  let toolName: String
  let toolTitle: String
  let toolKind: String?
  let toolInput: HarnessJSONValue?
}

extension HarnessHookToolPayload {
  init(call: HarnessACPToolCallInfo, kind: HarnessAgentKind, title: String) {
    self.init(
      toolUseId: call.toolCallId, toolName: kind.resolvedHookToolName(call), toolTitle: title,
      toolKind: call.kind, toolInput: call.rawInput)
  }
}

struct HarnessHookToolResult: Equatable, Sendable {
  let raw: HarnessJSONValue?
  let output: String?
}

extension HarnessHookToolResult {
  init(_ tool: HarnessTranscript.CompletedTool) {
    var parts: [String] = tool.entry.content.map { content in
      switch content {
      case .text(let text): text
      case .diff(let path, _, _): path
      }
    }
    parts.append(tool.entry.output)
    let joined = parts.filter { !$0.isEmpty }.joined(separator: "\n")
    self.init(raw: tool.call.rawOutput, output: joined.isEmpty ? nil : joined)
  }
}

enum HarnessHookToolStatus: String, Equatable, Sendable {
  case completed
  case failed

  init?(entryStatus: HarnessToolEntryStatus) {
    switch entryStatus {
    case .completed: self = .completed
    case .failed: self = .failed
    case .pending, .inProgress, .unknown: return nil
    }
  }
}

enum HarnessHookSessionEndReason: String, Equatable, Sendable {
  case closed
  case fatalExit = "fatal_exit"
}

enum HarnessHookNotification: Equatable, Sendable {
  case sessionStart(resumed: Bool)
  case userPromptSubmit(prompt: String, skill: String?)
  case postToolUse(
    HarnessHookToolPayload, status: HarnessHookToolStatus, result: HarnessHookToolResult)
  case stop
  case sessionEnd(reason: HarnessHookSessionEndReason)

  var event: HarnessHookEvent {
    switch self {
    case .sessionStart: .sessionStart
    case .userPromptSubmit: .userPromptSubmit
    case .postToolUse: .postToolUse
    case .stop: .stop
    case .sessionEnd: .sessionEnd
    }
  }
}

struct HarnessHookPermissionPayload: Equatable, Sendable {
  let tool: HarnessHookToolPayload
  let options: [HarnessACPPermissionOption]
}

enum HarnessHookPermissionDecision: Equatable, Sendable {
  case allow
  case deny
  case delegate
}

enum HarnessHookPermissionOutput: Equatable, Sendable {
  case decided(HarnessHookPermissionDecision, reason: String?)
  case noOpinion
  case malformed

  var decision: HarnessHookPermissionDecision {
    if case .decided(let decision, _) = self { return decision }
    return .delegate
  }
}

enum HarnessHookPermissionEvaluation: Equatable, Sendable {
  case decided(HarnessHookPermissionDecision)
  case cancelled
  case terminating
}
