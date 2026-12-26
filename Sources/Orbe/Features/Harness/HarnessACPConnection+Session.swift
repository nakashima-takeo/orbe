import Foundation

extension HarnessACPConnection {
  func openSession(
    options: HarnessACPStartOptions,
    delivery: HarnessSystemPromptDelivery,
    mcpServers: [HarnessACPMCPServer]
  ) async throws -> String {
    var params = Self.buildSessionParams(
      options: options, delivery: delivery, mcpServers: mcpServers)
    if let resumeId = options.resumeSessionId {
      params["sessionId"] = .string(resumeId)
      let raw = try await sendRequest(method: "session/resume", params: params)
      guard raw.objectValue != nil else {
        throw HarnessACPError.invalidResponse(method: "session/resume", detail: "オブジェクトではありません")
      }
      return resumeId
    }
    let raw = try await sendRequest(method: "session/new", params: params)
    guard let newId = raw["sessionId"]?.stringValue, !newId.isEmpty else {
      throw HarnessACPError.invalidResponse(method: "session/new", detail: "sessionId がありません")
    }
    return newId
  }

  private static func buildSessionParams(
    options: HarnessACPStartOptions,
    delivery: HarnessSystemPromptDelivery,
    mcpServers: [HarnessACPMCPServer]
  ) -> [String: HarnessJSONValue] {
    var params: [String: HarnessJSONValue] = [
      "cwd": .string(options.cwd),
      "mcpServers": .array(mcpServers.map(\.jsonValue)),
    ]
    var meta = options.kind.sessionMeta
    if !options.systemPrompt.isEmpty {
      switch delivery {
      case .standard:
        params["systemPrompt"] = .object([
          "mode": .string("append"),
          "content": .array([
            .object(["type": .string("text"), "text": .string(options.systemPrompt)])
          ]),
        ])
      case .antigravityMeta:
        var antigravity = meta["antigravity"]?.objectValue ?? [:]
        antigravity["systemPrompt"] = .object(["append": .string(options.systemPrompt)])
        meta["antigravity"] = .object(antigravity)
      }
    }
    if !meta.isEmpty { params["_meta"] = .object(meta) }
    return params
  }
}
