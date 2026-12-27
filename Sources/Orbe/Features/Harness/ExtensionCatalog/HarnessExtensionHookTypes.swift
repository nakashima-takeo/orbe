import Foundation

enum HarnessHookEvent: String, CaseIterable, Equatable, Hashable, Sendable {
  case sessionStart = "SessionStart"
  case userPromptSubmit = "UserPromptSubmit"
  case permissionRequest = "PermissionRequest"
  case postToolUse = "PostToolUse"
  case stop = "Stop"
  case sessionEnd = "SessionEnd"
}

struct HarnessExtensionHookHandler: Equatable, Sendable {
  let event: HarnessHookEvent
  let source: HarnessExtensionSource
  let plugin: String?
  let pluginRootPath: String
  let command: HarnessExtensionCommand?
  let args: [String]
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

struct HarnessExtensionHookEntry: Equatable, Sendable {
  let handler: HarnessExtensionHookHandler
  let isActive: Bool
}

struct HarnessExtensionRuntimeHook: Equatable, Sendable {
  let event: HarnessHookEvent
  let source: HarnessExtensionSource
  let plugin: String?
  let pluginRootPath: String
  let command: HarnessExtensionCommand
  let args: [String]
}
