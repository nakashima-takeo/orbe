import Foundation

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case other(String)

  var localizedMessage: String {
    switch self {
    case .adapterNotInstalled(let kind):
      if let kind {
        HarnessAdapterError.adapterNotInstalled(kind).localizedDescription
      } else {
        HarnessAdapterError.noAdapterInstalled.localizedDescription
      }
    case .other(let message):
      message
    }
  }

  static func from(_ error: Error) -> Self {
    if let adapterError = error as? HarnessAdapterError {
      switch adapterError {
      case .adapterNotInstalled(let kind):
        return .adapterNotInstalled(kind)
      case .noAdapterInstalled:
        return .adapterNotInstalled(nil)
      default:
        break
      }
    }
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    return .other(
      HarnessTextSanitizer.sanitizeErrorMessage(detail, fallback: "接続に失敗しました。"))
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  case fresh(failure: HarnessConnectFailure? = nil)
  case live(HarnessHub)
  case failed(String)
  case unavailable(HarnessTabUnavailableReason)
}

/// 致命終了直前に切り離し対象ハブから採取する読み取り専用の確定履歴スナップショット。
struct HarnessConversationSnapshot: Equatable, Sendable {
  let cwd: String
  let workspaceRootPath: String
  let title: String
  let sessions: [HarnessFrozenSession]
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
