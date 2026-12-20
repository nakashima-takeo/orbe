import Foundation

/// Orbe が発火するライフサイクルフックのイベント（`hooks.json` のイベント名と一致する）。
enum HarnessHookEvent: String, CaseIterable, Equatable, Hashable, Sendable {
  case sessionStart = "SessionStart"
  case userPromptSubmit = "UserPromptSubmit"
  case permissionRequest = "PermissionRequest"
  case postToolUse = "PostToolUse"
  case stop = "Stop"
  case sessionEnd = "SessionEnd"
}

/// `hooks.json` のハンドラ 1 件。`invalid` のとき `command` は `nil`。
struct HarnessExtensionHookHandler: Equatable, Sendable {
  let event: HarnessHookEvent
  let source: HarnessRoleSource
  let plugin: String?
  /// パッケージの正準ルート（子プロセスの作業ディレクトリと環境変数 `PLUGIN_ROOT`）。
  let pluginRootPath: String
  let command: HarnessExtensionCommand?
  let args: [String]
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

/// 設定確認用のハンドラ。単発は 2 層で合算するため上書き関係を持たない。
struct HarnessExtensionHookEntry: Equatable, Sendable {
  let handler: HarnessExtensionHookHandler
  let isActive: Bool
}

/// 実行対象のハンドラ。
struct HarnessExtensionRuntimeHook: Equatable, Sendable {
  let event: HarnessHookEvent
  let source: HarnessRoleSource
  let plugin: String?
  let pluginRootPath: String
  let command: HarnessExtensionCommand
  let args: [String]
}
