import Foundation

enum HarnessConfigStoreError: LogPublicError, LocalizedError, Equatable {
  case databaseUnavailable(String)
  case invalidPluginName(String)
  case invalidDigest(String)
  case invalidModel(String)
  case invalidEffort(String)
  case invalidPoolId(String)
  case invalidFallbackChain
  case invalidFallbackNote(HarnessFallbackCandidate.NoteValidationError)
  case instructionTooLarge(maxBytes: Int)
  case invalidInstructionContent(String)
  case operationFailed(HarnessStoreOperationFailure)

  static func operationFailed(_ message: String) -> Self {
    .operationFailed(.message(message))
  }

  var logPublicSummary: String {
    switch self {
    case .databaseUnavailable: "databaseUnavailable"
    case .operationFailed(let failure): failure.logPublicSummary
    default: "validationError"
    }
  }

  var errorDescription: String? {
    switch self {
    case .databaseUnavailable(let reason):
      "設定データベースを利用できません: \(reason)"
    case .invalidPluginName(let name):
      "プラグイン名が不正です: \(HarnessExtensionDiagnostic.safeLabel(name))"
    case .invalidDigest:
      "SHA-256 ダイジェストの形式が不正です。"
    case .invalidModel:
      "モデル名の形式が不正です。"
    case .invalidEffort:
      "effort の値の形式が不正です。"
    case .invalidPoolId(let poolId):
      "利用枠 ID が不正です: \(HarnessExtensionDiagnostic.safeLabel(poolId))"
    case .invalidFallbackChain:
      "フォールバック優先順が不正です（重複または上限超過）。"
    case .invalidFallbackNote(let error):
      error.errorDescription
    case .instructionTooLarge(let maxBytes):
      "指示本文のサイズが上限（\(maxBytes) バイト）を超えています。"
    case .invalidInstructionContent(let detail):
      "指示本文の内容が不正です: \(detail)"
    case .operationFailed(let detail):
      "設定データベースの操作に失敗しました: \(detail)"
    }
  }
}
