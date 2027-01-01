import Darwin
import Foundation

enum HarnessACPError: LogPublicError, LocalizedError, Equatable, Sendable {
  static let quotaExceededCode: Int64 = -32003

  case executableNotFound(String)
  case spawnFailed(executable: String, errno: Int32)
  case unsupportedProtocolVersion(HarnessJSONValue?)
  case unsupportedCapability(HarnessRequiredCapability)
  case invalidResponse(method: String, detail: String)
  case rpcError(method: String, code: Int64, message: String, data: HarnessJSONValue? = nil)
  case modelOptionUnavailable(requested: String)
  case effortUnavailable(HarnessUnavailableEffort)
  case approvalModeUnavailable(preferred: [String], detail: String?)
  case processExited(HarnessACPExitReason)
  case connectionClosed

  var logPublicSummary: String {
    switch self {
    case .executableNotFound: "executableNotFound"
    case .spawnFailed(_, let code): "spawnFailed: \(Log.posixSummary(code))"
    case .unsupportedProtocolVersion: "unsupportedProtocolVersion"
    case .unsupportedCapability(let capability): "unsupportedCapability(\(capability.rawValue))"
    case .invalidResponse: "invalidResponse"
    case .rpcError(_, let code, _, _): "rpcError(\(code))"
    case .modelOptionUnavailable: "modelOptionUnavailable"
    case .effortUnavailable: "effortUnavailable"
    case .approvalModeUnavailable: "approvalModeUnavailable"
    case .processExited(let reason): reason.logPublicSummary
    case .connectionClosed: "connectionClosed"
    }
  }

  var errorDescription: String? {
    switch self {
    case .executableNotFound(let executable):
      "ACP 実行ファイルが見つかりません: \(executable)"
    case .spawnFailed(let executable, let code):
      "ACP プロセスを起動できません（\(executable)）: \(String(cString: strerror(code)))"
    case .unsupportedProtocolVersion(let version):
      "未対応の ACP プロトコルバージョンです: \(String(describing: version))"
    case .unsupportedCapability(.resume):
      "必須機能 sessionCapabilities.resume が申告されていません。"
    case .unsupportedCapability(.systemPromptAppend):
      "必須機能 systemPrompt append が申告されていません。"
    case .invalidResponse(let method, let detail):
      "ACP 応答が不正です（\(method)）: \(detail)"
    case .rpcError(let method, let code, let message, _):
      "ACP RPC エラー（\(method), code \(code)）: \(message)"
    case .modelOptionUnavailable(let requested):
      "モデル設定項目が存在しないため、モデル \(requested) を指定できません。"
    case .effortUnavailable(let unavailable):
      HarnessMessages.effortUnavailable(unavailable)
    case .approvalModeUnavailable(let preferred, let detail):
      if let detail, !detail.isEmpty {
        "承認モード（\(preferred.joined(separator: ", "))）を適用できません: \(detail)"
      } else {
        "承認モード（\(preferred.joined(separator: ", "))）に対応する設定項目または選択肢が存在しません。"
      }
    case .processExited(let reason):
      reason.description
    case .connectionClosed:
      "ACP 接続は終了しています。"
    }
  }
}

private extension HarnessACPExitReason {
  var logPublicSummary: String {
    var summary = "processExited"
    if let cause {
      switch cause {
      case .requested: summary += " requested"
      case .stdoutEOFTimedOut: summary += " stdoutEOFTimedOut"
      case .stdinBroken(let code): summary += " stdinBroken: \(Log.posixSummary(code))"
      case .stdoutLineLimitExceeded: summary += " stdoutLineLimitExceeded"
      case .stdinBufferLimitExceeded: summary += " stdinBufferLimitExceeded"
      }
    }
    if let exitCode { summary += " exitCode \(exitCode)" }
    if let signal { summary += " signal \(signal)" }
    return summary
  }
}
