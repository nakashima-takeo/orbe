extension ControlServer {
  /// ジョブの登録と確認の動詞。
  static let jobDefinitionVerbs: [String: ControlVerb] = [
    "calendar_list": ControlVerb(
      ["calendarId": .string], .jobs(missing: "calendar", listCalendars)),
    "calendar_set": ControlVerb(
      ["definition": .json, "version": .int], .jobs(missing: "calendar", setCalendar)),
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
      ["workspaceId": .workspaceId, "definition": .json, "version": .int],
      .jobs(missing: "job", setJob)),
    "job_dry_run": ControlVerb(
      ["workspaceId": .workspaceId, "definition": .json, "days": .int],
      .jobs(missing: "job", dryRunJob)),
    "job_operate": ControlVerb(
      ["workspaceId": .workspaceId, "jobId": .string, "action": .string],
      .jobs(missing: "job", operateJob)),
    "job_export": ControlVerb(
      ["workspaceId": .workspaceId], .jobs(missing: "job", exportJobs)),
    "job_import": ControlVerb(
      ["workspaceId": .workspaceId, "bundle": .json], .jobs(missing: "job", importJobs)),
  ]
}
