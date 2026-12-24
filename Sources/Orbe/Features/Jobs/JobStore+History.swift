import Foundation
import OrbeJobCore

/// 実行の要約。定義も出力も読まずに作る。
struct RunSummary: Equatable {
  let id: UUID
  let job: JobKey
  let status: JobRunStatus
  let reason: String?
  /// 手動と `subjob` の起動では空文字。
  let triggerID: String
  let triggerKind: String
  let acceptedAt: Date
  let startedAt: Date?
  let endedAt: Date?
  let isCarriedOver: Bool
}

/// 実行の一覧。新しい順に並ぶ。
struct RunPage: Equatable {
  let runs: [RunSummary]
  /// 続きを読むときに `before` に渡す位置。nil なら、続きは無い。
  let next: Int?
}

struct RunDetail: Equatable {
  let summary: RunSummary
  let caller: StepAddress?
  let directory: String?
  let cancelRequested: Bool
  let artifacts: String
  let params: [String: JSONValue]
  let payload: JSONValue?
  let content: Result<JobRun, UnreadableContent>
  /// 動いているステップの会話。ステップの ID で引く。
  let openConversations: [String: UUID]
}

/// ログを読む範囲。
struct RunLogRange: Equatable {
  /// nil なら、すべてのステップ。
  let step: String?
  /// ステップごとの番号。nil なら、残っているすべての記録。
  let attempt: Int?
  /// 1 つの出力の、返す末尾のバイト数。
  let tailBytes: Int
}

/// 実行のログ。始まった順に並ぶ。
struct RunLog: Equatable {
  var attempts: [LoggedAttempt]
  /// 大きさの上限を超えたので、古い記録を省いた。
  let isTruncated: Bool
}

/// ステップを動かした記録。出力は末尾だけを持つ。
struct LoggedAttempt: Equatable {
  let step: String
  let number: Int
  let startedAt: Date
  let endedAt: Date?
  let succeeded: Bool?
  let reason: String?
  let exitCode: Int?
  let conversation: UUID?
  var output: OutputTail?
  var errorOutput: OutputTail?
  /// 返すバイト数に収まらなければ nil。
  let json: JSONValue?
  let jsonBytes: Int?
}

/// AI のステップが使った会話。
struct StepConversation: Equatable {
  let step: StepAddress
  let id: UUID
  let workspace: UUID
  /// ステップが失敗で終わっている。
  let hasFailed: Bool
}

/// 出力の末尾。
struct OutputTail: Equatable {
  let text: String
  /// 残っている出力の、全体のバイト数。
  let savedBytes: Int
  /// 先頭が欠けている。
  let isTruncated: Bool

  /// `tail` には UTF-8 の末尾を、`isTruncated` には、残す前に捨てた分があるかを渡す。
  init(_ tail: Data, savedBytes: Int, isTruncated: Bool) {
    // 切り出した位置が文字の途中なら、欠けた文字を捨てる。
    let bytes = tail.count < savedBytes ? tail.drop { $0 & 0xC0 == 0x80 } : tail[...]
    // swiftlint:disable:next optional_data_string_conversion
    text = String(decoding: bytes, as: UTF8.self)
    self.savedBytes = savedBytes
    self.isTruncated = isTruncated || tail.count < savedBytes
  }

  init(_ output: StepOutput, bytes: Int) {
    let saved = Data(output.text.utf8)
    self.init(saved.suffix(bytes), savedBytes: saved.count, isTruncated: output.isTruncated)
  }
}

extension JobStore {
  /// `before` の位置より前の実行を、新しい順に `limit` 件まで読む。ほかのジョブから呼ばれた実行は含まない。
  func history(in scope: JobScope, before: Int?, limit: Int) throws -> RunPage {
    try perform { try $0.history(in: scope, before: before, limit: limit) }
  }

  func detail(of run: UUID) throws -> RunDetail {
    try perform { database in
      guard let detail = try database.detail(of: run) else { throw JobStoreError.notFound }
      return detail
    }
  }

  func log(of run: UUID, _ range: RunLogRange) throws -> RunLog {
    try perform { database in
      try database.requireStep(range.step, of: run)
      if let step = range.step, let attempt = range.attempt {
        let kept = try database.attemptNumbers(of: StepAddress(run: run, step: step))
        try Self.require(attempt, of: step, in: kept)
      }
      return try database.log(of: run, range)
    }
  }

  /// `step` の最後の会話。`step` が nil なら、実行のすべてのステップの最後の会話。
  /// `subjob` で呼んだ先の会話も含む。最後に終わったものから順に並び、
  /// 終わっていないものが後に続く。
  func conversations(of run: UUID, step: String?) throws -> [StepConversation] {
    try perform { database in
      try database.requireStep(step, of: run)
      return try database.conversations(of: run, step: step)
    }
  }

  /// `conversation` を使った試行のある実行。
  func runs(using conversation: UUID) throws -> [UUID] {
    try perform { try $0.runs(using: conversation) }
  }

  /// `kept` は、残っている記録の番号。
  private static func require(
    _ attempt: Int, of step: String, in kept: ClosedRange<Int>?
  ) throws {
    if let kept, kept.contains(attempt) { return }
    if let kept, (1..<kept.lowerBound).contains(attempt) {
      throw JobStoreError.failed("attempt \(attempt) of step \"\(step)\" is no longer kept")
    }
    throw JobStoreError.failed("unknown attempt \(attempt) of step \"\(step)\"")
  }
}
