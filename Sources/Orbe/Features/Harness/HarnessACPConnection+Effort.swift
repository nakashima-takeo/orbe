import Foundation

struct HarnessReportedConfig: Equatable, Sendable {
  let model: HarnessModelChoice?
  let effort: HarnessReportedEffort?
}

extension HarnessACPConnection {
  func reportedConfig() -> HarnessReportedConfig {
    let options = ioQueue.sync { configOptions }
    return HarnessReportedConfig(
      model: Self.resolveModelChoice(from: options), effort: HarnessReportedEffort(options))
  }

  var lastSentEffort: String? { ioQueue.sync { sentEffort } }

  func applyEffort(
    _ rule: HarnessEffortRule,
    awaitingQuery: @Sendable (Task<String?, Never>) async -> String? = { await $0.value }
  ) async throws -> String? {
    let reported = reportedConfig()
    guard let effort = reported.effort else { return rule.currentEffort }
    let value: String
    switch rule.decision(kind: kind, model: reported.model?.currentValue) {
    case .keep:
      return rule.currentEffort
    case .send(let decided):
      value = decided
    case .sendCLISetting:
      let setting = await cliSetting(
        reported, recommended: rule.policy.recommended[kind] ?? [:], awaitingQuery: awaitingQuery)
      value = setting ?? reportedConfig().effort?.value ?? effort.value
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
        .invalidResponse, .modelOptionUnavailable, .approvalModeUnavailable, .rpcError:
        ioQueue.sync { sentEffort = value }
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
    ioQueue.sync { sentEffort = value }
  }

  private func cliSetting(
    _ reported: HarnessReportedConfig,
    recommended: [String: String],
    awaitingQuery: @Sendable (Task<String?, Never>) async -> String?
  ) async -> String? {
    guard let model = reported.model?.currentValue, let effort = reported.effort else {
      return nil
    }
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
