import Foundation
import OrbeJobCore
import OrbeSessionLog

/// 予定の回・実行・できごとで起動するきっかけの、応答に載せる形。予定の日時はカレンダーのタイムゾーン、ほかの日時は UTC で書く。
enum JobRunControlJSON {
  static func plan(_ entry: ListedPlannedRun) -> [String: Any] {
    let trigger = entry.schedule.address
    return [
      "workspaceId": trigger.job.workspace.uuidString, "jobId": trigger.job.id,
      "triggerId": trigger.trigger,
      "scheduledAt": entry.schedule.plan.text(of: entry.run.scheduledAt),
      "startsAt": entry.schedule.plan.text(of: entry.run.startsAt),
      "status": entry.run.status.rawValue,
    ]
  }

  /// `startsAt` は、待っているできごとで起動する時刻。
  static func eventTrigger(
    _ trigger: JobTrigger, _ state: EventTriggerState, startsAt: Date?
  ) -> [String: Any] {
    var fields: [String: Any] = [
      "triggerId": trigger.id, "kind": trigger.kind.rawValue,
      "state": state.stop == nil ? "active" : "stopped",
    ]
    fields["reason"] = state.stop?.reason
    fields["stoppedAt"] = (state.stop?.at).map(SessionEvent.iso8601)
    fields["startsAt"] = startsAt.map(SessionEvent.iso8601)
    if let check = state.lastCheck {
      var last: [String: Any] = [
        "at": SessionEvent.iso8601(check.at), "succeeded": check.succeeded,
      ]
      last["exitCode"] = check.exitCode
      last["reason"] = check.reason
      fields["lastCheck"] = last
    }
    return fields
  }

  static func emitted(_ event: EmittedEvent) -> [String: Any] {
    var fields: [String: Any] = [
      "jobId": event.trigger.job.id, "triggerId": event.trigger.trigger,
    ]
    switch event.outcome {
    case .accepted(let run):
      fields["result"] = "accepted"
      fields["runId"] = run.uuidString
    case .pending: fields["result"] = "pending"
    case .skipped(let run):
      fields["result"] = "skipped"
      fields["runId"] = run.uuidString
    case .closed: fields["result"] = "closed"
    case .notMatched: fields["result"] = "notMatched"
    case .stopped(let reason):
      fields["result"] = "stopped"
      fields["reason"] = reason
    case .failed(let run, let reason):
      fields["result"] = "failed"
      fields["runId"] = run.uuidString
      fields["reason"] = reason
    }
    return fields
  }

  static func summary(_ run: RunSummary, waits: [JobWait]) -> [String: Any] {
    var fields: [String: Any] = [
      "runId": run.id.uuidString, "workspaceId": run.job.workspace.uuidString,
      "jobId": run.job.id, "status": run.status.rawValue, "triggerKind": run.triggerKind,
      "acceptedAt": SessionEvent.iso8601(run.acceptedAt), "carriedOver": run.isCarriedOver,
      "waits": waits.map(wait),
    ]
    fields["reason"] = run.reason
    fields["triggerId"] = run.triggerID.isEmpty ? nil : run.triggerID
    fields["startedAt"] = run.startedAt.map(SessionEvent.iso8601)
    fields["endedAt"] = run.endedAt.map(SessionEvent.iso8601)
    return fields
  }

  private static func wait(_ wait: JobWait) -> [String: Any] {
    var fields: [String: Any] = [:]
    fields["stepId"] = wait.step
    switch wait.cause {
    case .previousRun: fields["cause"] = "previousRun"
    case .resources(let names):
      fields["cause"] = "resources"
      fields["resources"] = names.sorted()
    }
    return fields
  }

  /// `quotaWaits` は、ステップが利用枠の回復を待っていることの説明。ステップの ID で引く。
  static func detail(
    _ run: RunDetail, waits: [JobWait], quotaWaits: [String: String], isFull: Bool
  ) -> [String: Any] {
    var fields = summary(run.summary, waits: waits)
    fields["caller"] = run.caller.map { ["runId": $0.run.uuidString, "stepId": $0.step] }
    fields["directory"] = run.directory
    fields["worktree"] = run.worktree.map { worktree($0, of: run.summary.id) }
    fields["artifacts"] = run.artifacts
    let params = JSONValue.object(run.params)
    fields["params"] = shown(params, isFull: isFull)
    fields["paramsBytes"] = byteCount(params)
    fields["payload"] = run.payload.flatMap { shown($0, isFull: isFull) }
    fields["payloadBytes"] = run.payload.map(byteCount)
    fields["cancelRequested"] = run.cancelRequested
    switch run.content {
    case .success(let content):
      fields["steps"] = content.definition.steps.compactMap { step in
        content.steps[step.id].map {
          self.step(
            step, $0, quotaWait: quotaWaits[step.id],
            openConversation: run.openConversations[step.id])
        }
      }
    case .failure(let error): fields["error"] = error.reason
    }
    return fields
  }

  private static func shown(_ value: JSONValue, isFull: Bool) -> Any? {
    isFull || byteCount(value) <= JobLimits.shownValueBytes ? value.controlValue : nil
  }

  private static func byteCount(_ value: JSONValue) -> Int { value.compactText.utf8.count }

  private static func worktree(_ worktree: JobWorktree, of run: UUID) -> [String: Any] {
    let isMissing = worktree.state == .kept && worktree.condition(of: run) == .missing
    var fields: [String: Any] = [
      "path": worktree.path, "branch": worktree.branch, "commit": worktree.commit,
      "state": isMissing ? "missing" : worktree.state.rawValue,
    ]
    fields["note"] = worktree.note
    return fields
  }

  private static func step(
    _ step: JobStep, _ run: StepRun, quotaWait: String?, openConversation: UUID?
  ) -> [String: Any] {
    var fields: [String: Any] = [
      "stepId": step.id, "status": run.status.rawValue, "allowFailure": step.allowFailure,
      "forced": run.isForced,
    ]
    fields["mark"] = run.mark?.rawValue
    fields["reason"] = run.reason ?? quotaWait
    fields["exitCode"] = run.state.result?.exitCode
    fields["calledRunId"] = run.calledRun?.uuidString
    fields["conversationId"] = (run.state.result?.conversation ?? openConversation)?.uuidString
    return fields
  }

  static func attempt(_ attempt: LoggedAttempt) -> [String: Any] {
    var fields: [String: Any] = [
      "stepId": attempt.step, "attempt": attempt.number,
      "startedAt": SessionEvent.iso8601(attempt.startedAt),
    ]
    fields["endedAt"] = attempt.endedAt.map(SessionEvent.iso8601)
    fields["succeeded"] = attempt.succeeded
    fields["reason"] = attempt.reason
    fields["exitCode"] = attempt.exitCode
    fields["conversationId"] = attempt.conversation?.uuidString
    fields["stdout"] = attempt.output.map(output)
    fields["stderr"] = attempt.errorOutput.map(output)
    fields["json"] = attempt.json?.controlValue
    fields["jsonBytes"] = attempt.jsonBytes
    return fields
  }

  private static func output(_ output: OutputTail) -> [String: Any] {
    ["text": output.text, "truncated": output.isTruncated, "savedBytes": output.savedBytes]
  }
}
