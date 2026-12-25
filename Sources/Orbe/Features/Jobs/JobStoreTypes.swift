import Foundation
import OrbeJobCore

enum JobStoreError: Error, Equatable {
  /// 値は、使えない理由。
  case unavailable(String)
  /// 元にした版が、今の版と違う。`current` が nil なら、書き換える対象が無い。
  case versionMismatch(current: Int?)
  case notFound
  case failed(String)
}

extension JobStoreError: CustomStringConvertible {
  var description: String {
    switch self {
    case .unavailable(let reason), .failed(let reason): reason
    case .versionMismatch(let current?): "the current version is \(current)"
    case .versionMismatch(nil): "it does not exist"
    case .notFound: "not found"
    }
  }
}

/// 保存した内容が、今の検証を通らない。
struct UnreadableContent: Error, Equatable, CustomStringConvertible {
  let reason: String

  var description: String { reason }
}

struct StoredCalendar: Equatable {
  let id: String
  let version: Int
  /// 保存した定義。読めない定義も、直して保存し直せるように返す。
  let json: String
  let definition: Result<JobCalendarDefinition, UnreadableContent>
}

struct StoredResource: Equatable {
  let name: String
  let version: Int
  let capacity: Int
}

struct StoredJob: Equatable {
  let key: JobKey
  let version: Int
  let isEnabled: Bool
  /// 保存した定義。読めない定義も、直して保存し直せるように返す。
  let json: String
  let definition: Result<JobDefinition, UnreadableContent>
}

/// まとめて作ったものの版。キーは、ID かリソースの名前。
struct BundleVersions: Equatable {
  var calendars: [String: Int] = [:]
  var resources: [String: Int] = [:]
  var jobs: [String: Int] = [:]
}

struct StoredRun: Equatable {
  let id: UUID
  let job: JobKey
  let status: JobRunStatus
  let reason: String?
  /// 最初に受け付けた日時。やり直しても変わらない。
  let acceptedAt: Date
  /// 最初に始まった日時。やり直しても変わらない。
  let startedAt: Date?
  let endedAt: Date?
  let run: Result<JobRun, UnreadableContent>
}

/// 終わっていない実行を、続けられるかどうかで分けたもの。
struct UnfinishedRuns: Equatable {
  /// 続けられる実行。受け付けた順に並ぶ。
  let readable: [JobRun]
  /// 読めないので続けられない実行と、そこから呼ばれた実行。値は、続けられない理由。
  let unreadable: [UUID: String]
}

/// あるジョブの、1 つのきっかけ。
struct TriggerAddress: Hashable, Sendable {
  let job: JobKey
  let trigger: String
}

/// 予定の 1 回。日時は、元の予定日時。
struct PlannedRunKey: Hashable, Sendable {
  let trigger: TriggerAddress
  let scheduledAt: Date
}

/// ステップを 1 度動かした記録。やり直しと再試行のたびに増える。
struct StepAttempt: Equatable {
  /// 1 から始まる、ステップごとの番号。
  let number: Int
  let startedAt: Date
  let endedAt: Date?
  let end: StepAttemptEnd?
}

/// ステップを動かした結果。
struct StepAttemptEnd: Equatable, Sendable {
  let succeeded: Bool
  var reason: String?
  var exitCode: Int?
  var output: StepOutput?
  var errorOutput: StepOutput?
  var json: JSONValue?
}

/// 終わりの記録が無い、ステップを動かした記録。
struct OpenStepAttempt: Equatable {
  let step: StepAddress
  var conversation: UUID?
  /// 起動したプロセスグループの番号。空なら、プロセスは動き出していない。
  var processGroups: [pid_t] = []
}

enum StepAttemptEvent: Equatable, Sendable {
  case began(StepAddress)
  /// 使う会話を記録する。会話は、この記録を保存した後に作る。
  case assigned(StepAddress, conversation: UUID)
  /// プロセスグループを起動した。プロセスを動かす前に保存する。1 回の試行で、グループごとに 1 つずつ持てる。
  case launched(StepAddress, group: pid_t)
  case ended(StepAddress, StepAttemptEnd)
}

/// 監視コマンドを動かしたプロセスの記録。値は、その回の確認の ID。
enum WatchCheckEvent: Equatable, Sendable {
  /// プロセスグループを起動した。監視コマンドを動かす前に保存する。
  case launched(UUID, group: pid_t)
  case ended(UUID)

  var endedCheck: UUID? {
    if case .ended(let check) = self { check } else { nil }
  }
}

/// 終わりの記録が無い、監視コマンドの確認。
struct OpenWatchCheck: Equatable {
  let id: UUID
  let processGroup: pid_t
}

/// 実行を 1 周進める間（操作や終わりを状態に反映してから、次に始めるものを決めるまで）に変わったもの。別々に書くと、間で強制終了
/// したときに、同じ予定が 2 度起動するか、起動しないまま失われるので、まとめて 1 つのトランザクションで書く。
/// 動かした記録と、作業場の記録と、読めない実行の中断は、後から求め直せない。書けなかったものは、次の周の変化に足して渡す。
struct JobStateChanges: Equatable, Sendable {
  /// 受け付けた順に渡す。呼ばれた実行は、呼んだ実行より後になる。
  var runs: [JobRun] = []
  /// 起きた順に渡す。
  var attempts: [StepAttemptEvent] = []
  var plannedRuns: [PlannedRunKey: PlannedRun] = [:]
  /// 予定を評価し終えた時刻。
  var evaluations: [TriggerAddress: Date] = [:]
  /// できごとで起動するきっかけの、変わった後の状態。
  var triggers: [TriggerAddress: EventTriggerState] = [:]
  /// 起きた順に渡す。
  var checks: [WatchCheckEvent] = []
  /// 作業場の記録。キーは、作った実行。値が nil なら、記録を消す。
  var worktrees: [UUID: JobWorktree?] = [:]
  /// 読めないので、中断で終わらせる実行。値は、中断の理由。
  var unreadableRuns: [UUID: String] = [:]

  /// 先に起きた `earlier` の、動かした記録と、作業場の記録と、読めない実行の中断を足したもの。
  func adding(earlier: JobStateChanges) -> JobStateChanges {
    var changes = self
    changes.attempts = earlier.attempts + attempts
    changes.checks = earlier.checks + checks
    changes.worktrees = earlier.worktrees.merging(worktrees) { $1 }
    changes.unreadableRuns = earlier.unreadableRuns.merging(unreadableRuns) { $1 }
    return changes
  }
}
