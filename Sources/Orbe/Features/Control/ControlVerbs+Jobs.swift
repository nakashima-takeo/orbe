extension ControlServer {
  /// ジョブの登録と確認の動詞。
  static let jobDefinitionVerbs: [String: ControlVerb] = [
    "job_guide": ControlVerb(.connection(explainDefinitions)),
    "calendar_list": ControlVerb(
      ["calendarId": .string], .jobs(missing: "calendar", listCalendars)),
    "calendar_set": ControlVerb(
      ["definition": .jsonObject, "version": .int], .jobs(missing: "calendar", setCalendar)),
    "calendar_delete": ControlVerb(
      ["calendarId": .string], .jobs(missing: "calendar", deleteCalendar)),
    "job_resource_list": ControlVerb(.jobs(missing: "resource", listResources)),
    "job_resource_set": ControlVerb(
      ["name": .string, "capacity": .int, "version": .int],
      .jobs(missing: "resource", setResource)),
    "job_resource_delete": ControlVerb(
      ["name": .string], .jobs(missing: "resource", deleteResource)),
    "job_list": ControlVerb(
      ["workspaceId": .workspaceId], .jobs(missing: "job", listJobs)),
    "job_get": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string], .jobs(missing: "job", getJob)),
    "job_set": ControlVerb(
      ["workspaceId": .workspaceId, "definition": .jsonObject, "version": .int],
      .jobs(missing: "job", setJob)),
    "job_dry_run": ControlVerb(
      ["workspaceId": .workspaceId, "definition": .jsonObject, "days": .int],
      .jobs(missing: "job", dryRunJob)),
    "job_operate": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string, "action": .string],
      .jobs(missing: "job", operateJob)),
    "job_export": ControlVerb(
      ["workspaceId": .workspaceId], .jobs(missing: "job", exportJobs)),
    "job_import": ControlVerb(
      ["workspaceId": .workspaceId, "bundle": .jsonObject], .jobs(missing: "job", importJobs)),
  ]
}

extension ControlServer {
  /// 予定の回と実行の動詞。
  static let jobRunVerbs: [String: ControlVerb] = [
    "job_plan_list": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string, "days": .int],
      .jobs(missing: "job", listPlannedRuns)),
    "job_plan_operate": ControlVerb(
      [
        "workspaceId": .workspaceId, "jobId": .string, "triggerId": .string,
        "scheduledAt": .dateTime, "action": .string,
      ], .jobs(missing: "planned run", operatePlannedRun)),
    "job_plan_reschedule": ControlVerb(
      [
        "workspaceId": .workspaceId, "jobId": .string, "triggerId": .string,
        "scheduledAt": .dateTime, "startsAt": .dateTime,
      ], .jobs(missing: "planned run", reschedulePlannedRun)),
    "job_start": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string, "params": .jsonObject],
      .jobs(missing: "job", startJob)),
    "job_emit": ControlVerb(
      ["workspaceId": .workspaceId, "event": .string, "payload": .json],
      .jobs(missing: "workspace", emitEvent)),
    "job_run_list": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string, "before": .int, "limit": .int],
      .jobs(missing: "job", listJobRuns)),
    "job_run_get": ControlVerb(
      ["runId": .runId, "full": .bool], .jobs(missing: "run", getJobRun)),
    "job_run_wait": ControlVerb(
      ["runId": .runId, "timeoutMs": .int], .connection(waitForJobRun)),
    "job_run_log": ControlVerb(
      ["runId": .runId, "stepId": .string, "attempt": .int, "tailBytes": .int],
      .connection(readJobRunLog)),
    "job_open_conversation": ControlVerb(
      ["runId": .runId, "stepId": .string], .connection(openJobConversation)),
    "job_step_operate": ControlVerb(
      ["runId": .runId, "stepId": .string, "action": .string],
      .jobs(missing: "run", operateJobStep)),
    "job_rerun": ControlVerb(
      ["runId": .runId, "stepIds": .strings], .jobs(missing: "run", rerunJob)),
    "job_cancel": ControlVerb(["runId": .runId], .jobs(missing: "run", cancelJobRun)),
  ]
}
