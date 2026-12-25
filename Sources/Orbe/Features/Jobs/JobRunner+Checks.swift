import CryptoKit
import Foundation
import OrbeJobCore

/// 動かしている監視コマンド。
@MainActor
final class RunningCheck {
  enum State {
    /// 裏で、起動の内容を決めている。
    case preparing
    case running(BackgroundProcess)
  }

  let id = UUID()
  /// 動かし始めたときの内容。
  let trigger: EventTrigger
  let startedAt: Date
  var state = State.preparing
  /// 停止を求めた。結果は使わない。
  var isStopRequested = false

  init(_ trigger: EventTrigger, at startedAt: Date) {
    self.trigger = trigger
    self.startedAt = startedAt
  }
}

/// 監視コマンドを 1 回動かした結果。
private struct CheckEnd: Sendable {
  var exitCode: Int?
  /// 失敗した理由。
  var failure: String?
  /// 失敗したときの、標準エラーの末尾。出力は保存しないので、理由に添えて原因を追えるようにする。
  var errorOutput: String?
  /// 何度動かしても同じ失敗になる。
  var isPersistent = false
  /// 標準出力のハッシュ値。
  var outputDigest: String?
  /// 起動する実行へ渡す付帯情報。
  var payload: JSONValue?

  /// 記録に出す理由。
  var reason: String? {
    failure.map { failure in errorOutput.map { "\(failure); stderr: \($0)" } ?? failure }
  }
}

/// 監視コマンド。起動・記録・後始末の手順は、`command` のステップと同じ。
extension JobRunner {
  /// 失敗が何回続いたら知らせるか。失敗が続いているのを、変化が無いのと取り違えないようにするため。
  private static let failuresToReport = 3

  /// 監視を、きっかけの表と、終わっていない実行に合わせる。
  func syncWatching() {
    for address in eventTriggers.keys where runs.hasRun(of: address.job) {
      eventTriggers[address]?.noteRun()
    }
    stopOutdatedChecks()
    guard phase == .ready, !isUnsaved, !isQuitting else { return }
    let time = currentTime()
    for trigger in eventTriggers.values {
      if let next = nextCheck(of: trigger, after: time), next <= time { start(trigger, at: time) }
    }
  }

  /// `runs` の実行があることを、監視の状態に加える。実行の保存と分けて書くと、間で Orbe が終了したときに、次に見つける変化が、
  /// ジョブ自身によるものかもしれない、という情報が失われる。
  func noteRuns(_ runs: ActiveJobRuns, in changes: inout JobStateChanges) {
    for (address, trigger) in eventTriggers where runs.hasRun(of: address.job) {
      var state = changes.triggers[address] ?? trigger.state
      state.noteRun()
      if state != trigger.state { changes.triggers[address] = state }
    }
  }

  /// 監視コマンドを次に動かす時刻。動いている間と、ジョブの実行が始まるか終わるのを待つ間と、終わった実行の作業場の片付けを待つ間は nil。
  func nextCheck(of trigger: EventTrigger, after time: Date) -> Date? {
    let job = trigger.address.job
    let hasRun = runs.hasRun(of: job)
    guard checks[trigger.address] == nil,
      // 前に起動した実行がまだ始まっていなければ、それまでの変化は、その実行が扱う。
      !runs.hasWaitingRun(of: job, trigger: trigger.address.trigger),
      // 実行の間の変化では起動しないので、確かめても使わない。
      !(trigger.rules.skipsDuringRun && hasRun),
      // 作業場の片付けで消えるブランチと worktree も、実行による変化なので、片付けた後に確かめる。
      hasRun || !hasWorktreeToReclaim(of: job),
      let next = trigger.state.nextCheck(
        by: trigger.rules, now: time, isAfterRun: trigger.needsCheckAfterRun && !hasRun)
    else { return nil }
    return max(next, trigger.checkRetryAt ?? next)
  }

  private func start(_ trigger: EventTrigger, at time: Date) {
    let address = trigger.address
    let check = RunningCheck(trigger, at: time)
    guard case .watchCommand(let line, _, let timeout, _) = trigger.rules.source,
      let folder = workspaceFolder(address.job.workspace),
      let artifacts = try? store.artifacts(of: check.id),
      let outputFile = try? store.newOutputFile(of: check.id)
    else { return }
    checks[address] = check
    eventTriggers[address]?.needsCheckAfterRun = runs.hasRun(of: address.job)
    eventTriggers[address]?.checkRetryAt = nil
    launchQueue.async {
      let prepared = Result { () throws -> (JobCommand, BackgroundProcess.Spec) in
        do {
          try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        } catch {
          // エラーメッセージは、確認ごとのフォルダの名前を含み、毎回変わる。
          throw JobCommand.Unlaunchable(reason: "could not create a folder for the command")
        }
        let command = try JobCommand(
          line, timeLimitSeconds: timeout, idleTimeoutSeconds: nil,
          values: JobValues(triggerKind: .watchCommand),
          folder: folder, artifacts: artifacts.path, workspace: address.job.workspace)
        return (command, try command.spec(outputFile: outputFile))
      }
      Self.onMain { self.launch(check, prepared, outputFile: outputFile) }
    }
  }

  /// 一時停止した状態で起動する。
  private func launch(
    _ check: RunningCheck, _ prepared: Result<(JobCommand, BackgroundProcess.Spec), Error>,
    outputFile: URL
  ) {
    guard !check.isStopRequested else { return end(check, CheckEnd()) }
    let command: JobCommand
    let process: BackgroundProcess
    let record: (pid_t) -> ProcessGroupRecord
    do {
      let (prepared, spec) = try prepared.get()
      record = try store.groupRecords(of: check.id)
      command = prepared
      process = BackgroundProcess(spec, clock: clock)
    } catch {
      return end(check, CheckEnd(failure: Self.reason(error), isPersistent: true))
    }
    check.state = .running(process)
    process.startSuspended(
      record: record,
      onLaunch: { group in Self.onMain { self.resume(check, process, group) } },
      { outcome in
        let result = command.checkEnd(outcome, outputFile: outputFile)
        Self.onMain { self.end(check, result) }
      })
  }

  /// 起動したプロセスグループの番号を保存してから動かす。
  private func resume(_ check: RunningCheck, _ process: BackgroundProcess, _ group: pid_t) {
    guard phase == .ready, !check.isStopRequested else { return process.stop() }
    let launched = JobStateChanges(checks: [.launched(check.id, group: group)])
    do { try record(launched, then: process.resume) } catch {
      retry(check, after: error)
      stop(check)
    }
  }

  private func end(_ check: RunningCheck, _ end: CheckEnd) {
    let address = check.trigger.address
    checks[address] = nil
    defer { notifyIfIdle() }
    guard phase == .ready else { return }
    var next = runs
    var changes = JobStateChanges(checks: [.ended(check.id)])
    do {
      var isBasis = false
      if check.isStopRequested {
        eventTriggers[address]?.repeatCheck(startedAs: check.trigger)
      } else if let trigger = eventTriggers[address] {
        isBasis = try receive(end, of: check, trigger, in: &next, &changes)
      }
      let started = try startAndSave(next, adding: changes)
      if isBasis { eventTriggers[address]?.renewBasis() }
      follow(started)
    } catch {
      unsaved.checks.append(.ended(check.id))
      retry(check, after: error)
      armTimer()
    }
  }

  /// 保存できなければ、結果を捨てて、確かめ直す。前回の結果が変わらないので、同じ変化をもう一度見つける。
  private func retry(_ check: RunningCheck, after error: Error) {
    guard phase == .ready else { return }
    let address = check.trigger.address
    NSLog("%@", "[jobs] failed to save a watch command, retrying: \(error)")
    eventTriggers[address]?.checkRetryAt = currentTime() + Self.saveRetryInterval
    eventTriggers[address]?.repeatCheck(startedAs: check.trigger)
  }

  /// 戻り値は、この結果が次の確認と比べる元になるか。
  private func receive(
    _ end: CheckEnd, of check: RunningCheck, _ trigger: EventTrigger,
    in runs: inout ActiveJobRuns, _ changes: inout JobStateChanges
  ) throws -> Bool {
    guard case .watchCommand(_, _, _, let condition) = trigger.rules.source else { return false }
    let time = currentTime()
    var state = trigger.state
    let result = WatchCheck(
      at: time, succeeded: end.failure == nil, exitCode: end.exitCode, reason: end.reason,
      outputDigest: end.outputDigest, isFollowedByRun: trigger.needsCheckAfterRun)
    let isMet = state.record(result, on: condition)
    changes.triggers[trigger.address] = state
    if let failure = end.failure {
      let isLasting =
        condition == .outputChanged
        && state.lastCheck.map { $0.failures >= Self.failuresToReport } == true
      if end.isPersistent || isLasting {
        // 標準エラーは、認証の情報や、時刻などの毎回変わる値を含むことがあるので、知らせに出さない。
        report(.check, failure, of: trigger.address)
      }
    } else {
      clearReport(.check, of: trigger.address)
    }
    if isMet, let payload = end.payload {
      let hasRun = runs.hasRun(of: trigger.address.job)
      let previous = trigger.state.lastCheck
      let event = TriggerEvent(
        // 動いている間に時計が戻ると、始めた時刻が今より先になり、そのまま使うと起動がその分だけ遅れる。
        at: min(check.startedAt, time), payload: payload,
        // 最初の結果は変化ではないので、前の実行によるものかを問わない。
        isDuringRun: previous != nil && trigger.hadRun || hasRun,
        mayBeOwnChange: previous?.isFollowedByRun == true || hasRun)
      _ = try accept(event, at: trigger.address, asOf: time, in: &runs, &changes)
    }
    return condition.isBasis(result)
  }

  /// 止まったか、内容が変わったか、無くなったきっかけの監視コマンドを止める。
  private func stopOutdatedChecks() {
    for (address, check) in checks {
      let trigger = eventTriggers[address]
      let isCurrent =
        !isQuitting && trigger?.rules.trigger == check.trigger.rules.trigger
        && trigger?.state.stop == nil
      if !isCurrent { stop(check) }
    }
  }

  func stop(_ check: RunningCheck) {
    guard !check.isStopRequested else { return }
    check.isStopRequested = true
    if case .running(let process) = check.state { process.stop() }
  }
}

extension JobCommand {
  fileprivate func checkEnd(
    _ outcome: BackgroundProcess.Outcome, outputFile: URL
  ) -> CheckEnd {
    let end = self.end(outcome, outputFile: outputFile)
    guard end.succeeded, let output = end.output, let exitCode = end.exitCode else {
      return CheckEnd(
        exitCode: end.exitCode, failure: end.reason ?? "failed",
        errorOutput: end.errorOutput.flatMap { Self.tail(of: $0.text) },
        isPersistent: outcome.ending == .limited(.elapsed))
    }
    guard !output.isTruncated else {
      return CheckEnd(
        exitCode: exitCode, failure: "the output is larger than \(StepOutput.limit) bytes",
        isPersistent: true)
    }
    guard
      let payload = WatchCheck.payload(output: output.text, json: end.json, exitCode: exitCode)
    else {
      return CheckEnd(
        exitCode: exitCode, failure: "the JSON result is nested too deep", isPersistent: true)
    }
    let digest = SHA256.hash(data: outcome.stdout.data).map { String(format: "%02x", $0) }
    return CheckEnd(exitCode: exitCode, outputDigest: digest.joined(), payload: payload)
  }

  /// 末尾の 1,000 文字まで。改行と制御文字は空白にし、続く空白は 1 つにまとめる。空なら nil。
  private static func tail(of text: String) -> String? {
    let words = text.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters))
    let shown = words.filter { !$0.isEmpty }.joined(separator: " ").suffix(1000)
    return shown.isEmpty ? nil : String(shown)
  }
}
