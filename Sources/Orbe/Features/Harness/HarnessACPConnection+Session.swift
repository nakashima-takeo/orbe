import Foundation

extension HarnessACPConnection {
  var contextPosition: HarnessContextPosition? {
    ioQueue.sync {
      turnContextPosition.id.map {
        HarnessContextPosition(kind: kind, sessionId: sessionId, id: $0)
      }
    }
  }

  func openSession(
    options: HarnessACPStartOptions,
    delivery: HarnessSystemPromptDelivery,
    mcpServers: [HarnessACPMCPServer]
  ) async throws -> String {
    var params = Self.buildSessionParams(
      options: options, delivery: delivery, mcpServers: mcpServers)
    switch options.opening {
    case .new:
      return try await createSession(method: "session/new", params: params)
    case .resume(let resumeId):
      params["sessionId"] = .string(resumeId)
      let raw = try await sendRequest(method: "session/resume", params: params)
      guard raw.objectValue != nil else {
        throw HarnessACPError.invalidResponse(method: "session/resume", detail: "オブジェクトではありません")
      }
      return resumeId
    case .fork(let position):
      return try await createSession(
        method: "session/fork", params: options.kind.forkParams(params, at: position))
    }
  }

  private func createSession(
    method: String, params: [String: HarnessJSONValue]
  ) async throws -> String {
    let raw = try await sendRequest(method: method, params: params)
    guard let newId = raw["sessionId"]?.stringValue, !newId.isEmpty else {
      throw HarnessACPError.invalidResponse(method: method, detail: "sessionId がありません")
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
