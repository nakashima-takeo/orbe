import Foundation

final class HarnessTurnState {
  let startedApprovalMode: String?
  let startedAt: Date
  let startedUptime: TimeInterval
  var cancelled: HarnessCancelCause?
  var forcedFailureReason: String?
  /// `agy` が利用枠の上限到達時に本文へ挟む警告（改行直後の `⚠ `）を受け取ったか。
  var agyQuotaWarningDetected = false
  /// チャンク境界をまたぐ警告検知用の直近末尾 2 文字。ターン冒頭は改行直後とみなす。
  var agyTrailingChars = "\n"
  /// 警告の先頭（直前の改行）が進行中の発話の何バイト目から始まるか（初めて検知したときだけ記録する）。
  var agyWarningSpeechStartUTF8Offset: Int?

  init(startedApprovalMode: String?, startedAt: Date, startedUptime: TimeInterval) {
    self.startedApprovalMode = startedApprovalMode
    self.startedAt = startedAt
    self.startedUptime = startedUptime
  }
}

/// ターン中に確定した利用枠の上限到達。
struct HarnessTurnQuotaExceeded: Equatable, Sendable {
  enum Source: Equatable, Sendable {
    /// `claude` / `codex` の JSON-RPC `-32003`。
    case acpError
    /// `agy` の警告文言と `agy usage --json` の残量 0 の両方で確定したもの。
    case agyWarningVerified
  }

  let poolId: String?
  let meterId: String?
  let resetsAt: Date?
  let rateLimit: HarnessACPClaudeRateLimit?
  let source: Source
}

enum HarnessTurnFailureKind: Equatable, Sendable {
  case general
  case quotaExceeded(HarnessTurnQuotaExceeded)
  /// 自動引き継ぎで優先順の全候補が使えず、回復を待たずに止めた。
  case fallbackExhausted(HarnessFallbackExhaustedDetail)
}

struct HarnessTurnFailure: Equatable, Sendable {
  let message: String
  let kind: HarnessTurnFailureKind

  static func general(_ message: String) -> HarnessTurnFailure {
    HarnessTurnFailure(message: message, kind: .general)
  }
}

enum HarnessTurnResult: Equatable {
  case completed(HarnessTurnMeta)
  case cancelled(HarnessCancelCause)
  case failed(HarnessTurnFailure)
}

/// `agy` の警告文言を受けた後の利用枠裏取り結果。
enum HarnessAgyExhaustionVerification: Equatable, Sendable {
  case exhausted(poolId: String?, resetsAt: Date?)
  case notExhausted
  /// 取得失敗・取消・構成変更などで判定できない（上限到達とはみなさない）。
  case inconclusive
}
