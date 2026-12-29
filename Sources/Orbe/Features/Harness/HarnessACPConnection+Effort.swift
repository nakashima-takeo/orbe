import Foundation

struct HarnessReportedConfig: Equatable, Sendable {
  let model: String?
  let effort: HarnessReportedEffort?

  init(_ options: [HarnessACPConfigOption]) {
    let model = HarnessACPConnection.resolveModelChoice(from: options)?.currentValue
    self.model = model.flatMap { HarnessIdentifier.isValidModelName($0) ? $0 : nil }
    effort = HarnessReportedEffort(options)
  }

  func requireChoice(of rule: HarnessEffortRule) throws {
    guard let choice = rule.requiredChoice else { return }
    guard model == choice.model else {
      throw HarnessACPError.invalidResponse(
        method: "session/set_config_option", detail: HarnessMessages.requiredModelMismatch)
    }
    guard effort?.value == choice.effort else {
      throw HarnessACPError.invalidResponse(
        method: "session/set_config_option", detail: HarnessMessages.requiredEffortMismatch)
    }
  }
}

extension HarnessACPConnection {
  var latestConfigOptions: [HarnessACPConfigOption] {
    ioQueue.sync { configOptions }
  }

  func reportedConfig() -> HarnessReportedConfig {
    HarnessReportedConfig(latestConfigOptions)
  }

  func applyEffort(
    _ rule: HarnessEffortRule,
    awaitingQuery: @Sendable (Task<String?, Never>) async -> String? = { await $0.value }
  ) async throws -> String? {
    let reported = reportedConfig()
    let value: String
    switch (rule.decision(kind: kind, model: reported.model), reported.effort) {
    case (.sendRequired(let choice), let effort):
      let options = effort?.selectableOptions(for: kind) ?? []
      if let unavailable = choice.unavailability(in: options) {
        throw HarnessACPError.effortUnavailable(unavailable)
      }
      try await sendEffort(choice.effort)
      return choice.effort
    case (.keep, _), (_, nil):
      return rule.currentEffort
    case (.send(let decided), _):
      value = decided
    case (.sendCLISetting, let effort?):
      let setting = await cliSetting(
        reported, recommended: rule.policy.recommended[kind] ?? [:], awaitingQuery: awaitingQuery)
      guard let setting else { return reportedConfig().effort?.value ?? effort.value }
      value = setting
    }
    try await sendEffortAcceptingRejection(value)
    return value
  }

  func sendEffortAcceptingRejection(_ value: String) async throws {
    do {
      try await sendEffort(value)
    } catch let error as HarnessACPError {
      switch error {
      case .processExited, .connectionClosed:
        throw error
      case .executableNotFound, .spawnFailed, .unsupportedProtocolVersion, .unsupportedCapability,
        .invalidResponse, .modelOptionUnavailable, .effortUnavailable, .approvalModeUnavailable,
        .rpcError:
        break
      }
    }
  }

  func sendEffort(_ value: String) async throws {
    guard let configId = reportedConfig().effort?.configId else { return }
    _ = try await sendRequest(
      method: "session/set_config_option",
      params: [
        "sessionId": .string(sessionId),
        "configId": .string(configId),
        "value": .string(value),
      ]
    )
  }

  private func cliSetting(
    _ reported: HarnessReportedConfig,
    recommended: [String: String],
    awaitingQuery: @Sendable (Task<String?, Never>) async -> String?
  ) async -> String? {
    guard let model = reported.model, let effort = reported.effort else { return nil }
    let query = HarnessCLIEffortQuery(
      kind: kind, model: model, cwd: cwd, options: effort.options, recommended: recommended[model])
    guard let params = query.params else { return query.value(atOpening: openingEffort) }
    return await awaitingQuery(Task { await self.run(query, params: params) })
  }

  private func run(
    _ query: HarnessCLIEffortQuery, params: [String: HarnessJSONValue]
  ) async -> String? {
    await withTaskGroup(of: String?.self) { group in
      group.addTask {
        let response = try? await self.sendCancellableRequest(
          method: HarnessCLIEffortQuery.method, params: params)
        return response.flatMap(query.value(in:))
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(HarnessStandaloneModelProbeProvider.defaultTimeout))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }
}
