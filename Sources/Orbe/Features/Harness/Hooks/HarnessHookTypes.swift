import Foundation

/// フックの解決元。イベント発火時にメインスレッドで I/O なしに捕捉し、カタログの読込はバックグラウンドスレッドで行う。
enum HarnessHookResolutionSource: Sendable {
  /// 発火時点の設定で統一カタログを読む。
  case live(
    config: HarnessConfigSnapshot, userRoot: URL, repositoryPath: String, workspaceId: UUID)
  /// 固定のハンドラ（カタログに接続しない会話とテスト）。
  case fixed([HarnessExtensionRuntimeHook])

  static let none = HarnessHookResolutionSource.fixed([])

  var isEmpty: Bool {
    if case .fixed(let hooks) = self { return hooks.isEmpty }
    return false
  }

  /// バックグラウンドスレッドから呼ぶ。`hooks.json` が 1 件も無ければ統一カタログを読まない。
  func resolve(_ event: HarnessHookEvent) -> [HarnessExtensionRuntimeHook] {
    switch self {
    case .fixed(let hooks):
      return hooks.filter { $0.event == event }
    case .live(let config, let userRoot, let repositoryPath, let workspaceId):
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

/// 全イベント共通の入力項目（発火元のセッション）。
struct HarnessHookSessionContext: Equatable, Sendable {
  let conversationId: String
  let sessionId: String
  /// エージェントの作業ディレクトリ。
  let cwd: String
  let kind: HarnessAgentKind
  let isRoot: Bool
  let role: String?
}

/// ツール呼び出しの入力項目（`PostToolUse`・`PermissionRequest`）。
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

/// ツール完了の結果。ACP の構造化結果と表示用の内容は別の経路で届くため、両方をそのまま渡す。
struct HarnessHookToolResult: Equatable, Sendable {
  /// ACP の `rawOutput`。
  let raw: HarnessJSONValue?
  /// 表示用の内容（本文・差分のパス・端末出力）の連結。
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
  /// タブ閉鎖・`close_tab`・workspace 削除。
  case closed
  /// 親の致命終了。
  case fatalExit = "fatal_exit"
}

/// 非ブロックで実行するイベント。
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

/// 全ハンドラの実行が完了したときの裁定。
enum HarnessHookPermissionDecision: Equatable, Sendable {
  case allow
  case deny
  /// 意見なし（利用者の確認へ委ねる）。
  case delegate
}

/// `PermissionRequest` のハンドラ 1 件の出力の読み取り結果。
enum HarnessHookPermissionOutput: Equatable, Sendable {
  case decided(HarnessHookPermissionDecision, reason: String?)
  /// 起動失敗・時間切れ・出力上限超過・非ゼロ終了・空出力。
  case noOpinion
  /// 終了コード 0 で、空でない出力が裁定の形式に合わない。
  case malformed

  var decision: HarnessHookPermissionDecision {
    if case .decided(let decision, _) = self { return decision }
    return .delegate
  }
}

/// `PermissionRequest` の評価結果。途中で取り消された評価は先行ハンドラの `allow` を含めて結果を持たない。
enum HarnessHookPermissionEvaluation: Equatable, Sendable {
  case decided(HarnessHookPermissionDecision)
  case cancelled
  /// アプリの終了処理が始まった。
  case terminating
}
