import Foundation

enum HarnessStoreError: LogPublicError, LocalizedError, Equatable {
  case databaseUnavailable(String)
  case invalidConversationId(String)
  case conversationNotFound(String)
  case corruptConversation(String)
  case invalidWorkspaceRootPath
  case invalidSyncBatch(String)
  case operationFailed(String)

  var logPublicSummary: String {
    switch self {
    case .databaseUnavailable: "databaseUnavailable"
    case .invalidConversationId: "invalidConversationId"
    case .conversationNotFound: "conversationNotFound"
    case .corruptConversation: "corruptConversation"
    case .invalidWorkspaceRootPath: "invalidWorkspaceRootPath"
    case .invalidSyncBatch: "invalidSyncBatch"
    case .operationFailed: "operationFailed"
    }
  }

  var errorDescription: String? {
    switch self {
    case .databaseUnavailable(let reason):
      "会話データベースを利用できません: \(reason)"
    case .invalidConversationId(let id):
      "会話 ID が不正です: \(id)"
    case .conversationNotFound(let id):
      "会話が見つかりません: \(id)"
    case .corruptConversation(let id):
      "会話データが破損しているため読み込めません: \(id)"
    case .invalidWorkspaceRootPath:
      "workspace のルートパスが空です。"
    case .invalidSyncBatch(let detail):
      "同期バッチの構造が不正です: \(detail)"
    case .operationFailed(let detail):
      "会話データベースの操作に失敗しました: \(detail)"
    }
  }
}
