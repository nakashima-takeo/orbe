import Foundation

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case adapterSetupRequired(kind: HarnessAgentKind?, message: String)
  case other(String)

  var localizedMessage: String {
    switch self {
    case .adapterNotInstalled(let kind):
      if let kind {
        HarnessAdapterError.adapterNotInstalled(kind).localizedDescription
      } else {
        HarnessAdapterError.noAdapterInstalled.localizedDescription
      }
    case .adapterSetupRequired(_, let message), .other(let message):
      message
    }
  }

  static func from(_ error: Error) -> Self {
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    let sanitized = HarnessTextSanitizer.sanitizeErrorMessage(
      detail, fallback: "接続に失敗しました。")
    if let adapterError = error as? HarnessAdapterError {
      switch adapterError {
      case .adapterNotInstalled(let kind):
        return .adapterNotInstalled(kind)
      case .noAdapterInstalled:
        return .adapterNotInstalled(nil)
      case .invalidCustomCommand(let kind, _), .corruptManagedAdapter(let kind, _),
        .missingNodeRuntime(let kind):
        return .adapterSetupRequired(kind: kind, message: sanitized)
      case .unsafeManagedPath:
        return .adapterSetupRequired(kind: nil, message: sanitized)
      default:
        break
      }
    }
    return .other(sanitized)
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  case fresh(failure: HarnessConnectFailure? = nil)
  case live(HarnessHub)
  case failed(String, snapshot: HarnessConversationSnapshot? = nil)
  case unavailable(HarnessTabUnavailableReason)
}

/// 致命終了直前に切り離し対象ハブから採取する読み取り専用の確定履歴スナップショット。
struct HarnessConversationSnapshot: Equatable, Sendable {
  let cwd: String
  let approvalPolicy: HarnessApprovalPolicy
  let sessions: [HarnessFrozenSession]

  init(
    cwd: String,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    sessions: [HarnessFrozenSession]
  ) {
    self.cwd = cwd
    self.approvalPolicy = approvalPolicy
    self.sessions = sessions
  }
}

struct HarnessFrozenSession: Equatable, Sendable {
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let role: String?
  let roleSource: HarnessRoleSource?
  let model: String?
  let entries: [HarnessEntry]
}
