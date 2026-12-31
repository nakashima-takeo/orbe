struct HarnessCLIEffortQuery: Equatable, Sendable {
  static let method = "session/options"

  let kind: HarnessAgentKind
  let model: String
  let cwd: String
  let options: [HarnessEffortOption]
  let recommended: String?

  var params: [String: HarnessJSONValue]? {
    switch kind {
    case .claude:
      [
        "cwd": .string(cwd),
        "_meta": .object([
          "claudeCode": .object(["options": .object(["model": .string(model)])])
        ]),
      ]
    case .codex: ["cwd": .string(cwd)]
    case .agy: nil
    }
  }

  func value(in response: HarnessJSONValue) -> String? {
    let configOptions = HarnessACPDecode.configOptions(
      response["configOptions"]?.arrayValue ?? [])
    guard let reported = HarnessReportedEffort(configOptions)?.value else { return nil }
    switch kind {
    case .claude: return reported
    case .codex:
      return (options.option(reported) ?? recommended.flatMap(options.option))?.value
    case .agy: return nil
    }
  }

  func value(atOpening opening: String?) -> String? {
    opening.flatMap { options.option($0)?.value }
  }
}
