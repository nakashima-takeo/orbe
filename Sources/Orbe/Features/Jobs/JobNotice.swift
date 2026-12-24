import Foundation
import OrbeJobCore

/// ジョブから利用者への知らせ。
struct JobNotice: Equatable {
  enum Event: Equatable {
    /// `run` は、いちばん外側の実行。
    case waitingInput(run: UUID, ConversationWait)
    case failed(run: UUID)
    case succeeded(run: UUID)
  }

  let job: JobKey
  let name: String
  let event: Event

  var wait: ConversationWait? {
    if case .waitingInput(_, let wait) = event { wait } else { nil }
  }

  var run: UUID {
    switch event {
    case .waitingInput(let run, _), .failed(let run), .succeeded(let run): run
    }
  }
}

/// 会話が確認待ちになってから、答えを受け取るか終わるまでの 1 回。
/// その間に問い合わせが増えても、同じ 1 回とみなす。
struct ConversationWait: Equatable {
  let id = UUID()
  let conversation: UUID
  let since: TimerClock.Instant
}

extension JobNotice {
  private init?(_ run: JobRun, _ event: Event, _ kind: JobNotify.Event) {
    guard run.definition.notify.includes(kind) else { return nil }
    self.init(job: run.job, name: run.definition.name ?? run.definition.id, event: event)
  }

  /// `outermost` は、いちばん外側の実行。
  init?(_ wait: ConversationWait, in outermost: JobRun) {
    self.init(outermost, .waitingInput(run: outermost.id, wait), .waitingInput)
  }

  /// 知らせるのは、いちばん外側の実行の成功と失敗だけ。
  init?(ended run: JobRun) {
    guard run.caller == nil else { return nil }
    switch run.status {
    case .failed: self.init(run, .failed(run: run.id), .failed)
    case .succeeded: self.init(run, .succeeded(run: run.id), .succeeded)
    default: return nil
    }
  }
}

extension JobRunner {
  /// 知らせるかどうかをまだ決めていない確認待ちの知らせ。
  func takeWaitNotices() -> [JobNotice] {
    conversations.filter { $0.wait != $0.consideredWait }.compactMap { running in
      running.consideredWait = running.wait
      return waitNotice(of: running)
    }
  }

  /// 確認待ちの知らせのうち、いちばん長く待っているもの。
  var longestWaitNotice: JobNotice? {
    conversations.filter { $0.wait == $0.consideredWait }
      .compactMap { running in
        running.wait.flatMap { wait in waitNotice(of: running).map { (wait.since, $0) } }
      }
      .min { $0.0 < $1.0 }?.1
  }

  private func waitNotice(of running: RunningConversation) -> JobNotice? {
    guard let wait = running.wait, let run = runs[running.address.run] else { return nil }
    return JobNotice(wait, in: runs.callers(of: run).last ?? run)
  }
}

extension ActiveJobRuns {
  /// `run` を呼んだ実行。内側から外側へ並ぶ。
  func callers(of run: JobRun) -> [JobRun] {
    Array(sequence(first: run) { run in run.caller.flatMap { self[$0.run] } }.dropFirst())
  }
}
