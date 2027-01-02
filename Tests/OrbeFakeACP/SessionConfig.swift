import Darwin
import Foundation

struct FakeModelEfforts: Decodable {
  let values: [String]
  let recommended: String?
}

extension FakeACPServer {
  static let aliases = ["large": "fake-large"]

  func resolveModel(_ value: String) -> String? {
    let resolved = Self.aliases[value] ?? value
    return config.models.contains(resolved) ? resolved : nil
  }

  func makeConfigOptions(for session: FakeSession) -> [[String: Any]] {
    stateLock.lock()
    let (model, mode, effort) = (session.model, session.mode, session.effort)
    stateLock.unlock()
    let modeOptions = config.cliStyle.modeOptions.map { ["value": $0, "name": $0] }
    var options: [[String: Any]] = [
      [
        "id": "mode",
        "name": "Mode",
        "category": "mode",
        "type": "select",
        "currentValue": mode,
        "options": modeOptions,
      ],
      modelOption(current: model, declaresEfforts: false),
    ]
    if let effort { options.append(effortOption(model: model, current: effort)) }
    return options
  }

  func currentModel(of session: FakeSession) -> String {
    stateLock.lock()
    defer { stateLock.unlock() }
    return session.model
  }

  func currentMode(of session: FakeSession) -> String {
    stateLock.lock()
    defer { stateLock.unlock() }
    return session.mode
  }

  func setSessionModel(_ session: FakeSession, to model: String) {
    stateLock.lock()
    session.model = model
    session.effort = effortAfterSwitch(to: model, from: session)
    stateLock.unlock()
  }

  func setSessionEffort(_ session: FakeSession, to effort: String) {
    stateLock.lock()
    session.effort = effort
    stateLock.unlock()
  }

  func effortOfCLISettings(for model: String) -> String? {
    guard let efforts = config.efforts[model] else { return nil }
    if config.cliStyle == .claude { return config.cliEffort ?? "default" }
    if let effort = config.cliEffort, efforts.values.contains(effort) { return effort }
    return efforts.recommended ?? efforts.values.last
  }

  func handleSessionOptions(id: Any, params: [String: Any]) {
    guard supportsSessionOptions else {
      sendError(id: id, code: -32601, message: "method not found: session/options")
      return
    }
    let claudeOptions = (params["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any]
    let requested = (claudeOptions?["options"] as? [String: Any])?["model"] as? String
    let model =
      config.cliStyle == .claude
      ? requested.flatMap(resolveModel) ?? config.models[0] : config.models[0]
    var options = [
      modelOption(current: config.models[0], declaresEfforts: clientDeclaresModelEfforts)
    ]
    if let effort = effortOfCLISettings(for: model) {
      options.append(effortOption(model: model, current: effort))
    }
    guard !config.optionsHang else { return }
    sendResult(id: id, result: ["configOptions": options])
  }

  var supportsSessionOptions: Bool { !config.efforts.isEmpty && config.cliStyle != .agy }

  func handleSetConfigOption(id: Any, params: [String: Any]) {
    guard let sessionId = params["sessionId"] as? String,
      let session = session(for: sessionId),
      let rawValue = params["value"] as? String
    else {
      let requested = params["value"].map { String(describing: $0) } ?? "nil"
      sendError(id: id, code: -32602, message: "invalid config option: \(requested)")
      return
    }
    switch params["configId"] as? String ?? "model" {
    case "mode":
      guard config.cliStyle.modeOptions.contains(rawValue) else {
        sendError(id: id, code: -32602, message: "unknown mode: \(rawValue)")
        return
      }
      stateLock.lock()
      session.mode = rawValue
      stateLock.unlock()
      if let model = config.modelAfterModeSwitch { setSessionModel(session, to: model) }
      if let effort = config.effortAfterModeSwitch { setSessionEffort(session, to: effort) }
    case config.cliStyle.effortConfigId:
      setEffort(rawValue, id: id, session: session)
      return
    default:
      guard let resolved = resolveModel(rawValue) else {
        sendError(id: id, code: -32602, message: "unknown model: \(rawValue)")
        return
      }
      guard resolved != config.rejectedModel else {
        sendError(id: id, code: -32603, message: "model switch rejected: \(resolved)")
        return
      }
      setSessionModel(session, to: resolved)
      if config.announcesModelSwitch { sendConfigUpdate(for: session) }
      guard resolved != config.modelRejectedAfterSwitch else {
        sendError(id: id, code: -32603, message: "model switch failed: \(resolved)")
        return
      }
    }
    sendResult(id: id, result: ["configOptions": makeConfigOptions(for: session)])
  }

  private func setEffort(_ value: String, id: Any, session: FakeSession) {
    let values = effortValues(of: currentModel(of: session))
    afterEffortGate { [self] in
      guard values.contains(value), value != config.rejectedEffort else {
        sendError(id: id, code: -32602, message: "unknown effort: \(value)")
        return
      }
      stateLock.lock()
      session.effort = config.effortAppliedInstead ?? value
      session.isEffortExplicit = true
      stateLock.unlock()
      sendResult(id: id, result: ["configOptions": makeConfigOptions(for: session)])
    }
  }

  private func afterEffortGate(_ body: @escaping () -> Void) {
    afterGate(config.effortGatePath, body)
  }

  func afterGate(_ path: String?, _ body: @escaping () -> Void) {
    guard let path else { return body() }
    DispatchQueue.global().async {
      while access(path, F_OK) != 0 { usleep(2_000) }
      body()
    }
  }

  private func effortValues(of model: String) -> [String] {
    guard let values = config.efforts[model]?.values else { return [] }
    return config.cliStyle == .claude ? ["default"] + values : values
  }

  private func effortAfterSwitch(to model: String, from session: FakeSession) -> String? {
    guard let efforts = config.efforts[model] else { return nil }
    if config.cliStyle == .claude, !session.isEffortExplicit {
      return effortOfCLISettings(for: model)
    }
    if let effort = session.effort, efforts.values.contains(effort) { return effort }
    return efforts.recommended ?? efforts.values.last
  }

  private func modelOption(current: String, declaresEfforts: Bool) -> [String: Any] {
    let flat = config.models.map { model -> [String: Any] in
      var option: [String: Any] = ["value": model, "name": model]
      if model == "default" { option["description"] = config.defaultModelDescription }
      if declaresEfforts, let efforts = config.efforts[model] {
        var declared: [String: Any] = ["values": efforts.values]
        declared["recommended"] = efforts.recommended
        option["_meta"] = ["jetbrains": ["air": ["version": 1, "reasoningEfforts": declared]]]
      }
      return option
    }
    return [
      "id": "model",
      "name": "Model",
      "category": "model",
      "type": "select",
      "currentValue": current,
      "options": config.groupedModels
        ? [["group": "default", "name": "Default", "options": flat]] : flat,
    ]
  }

  private func effortOption(model: String, current: String) -> [String: Any] {
    return [
      "id": config.cliStyle.effortConfigId,
      "name": "Effort",
      "category": "thought_level",
      "type": "select",
      "currentValue": current,
      "options": effortValues(of: model).map { ["value": $0, "name": $0.capitalized] },
    ]
  }
}
