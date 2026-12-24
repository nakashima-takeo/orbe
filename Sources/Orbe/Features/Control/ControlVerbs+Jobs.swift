extension ControlServer {
  /// ジョブの登録と確認の動詞。
  static let jobDefinitionVerbs: [String: ControlVerb] = [
    "job_list": ControlVerb(
      ["workspaceId": .workspaceId], .jobs(missing: "job", listJobs))
  ]
}
