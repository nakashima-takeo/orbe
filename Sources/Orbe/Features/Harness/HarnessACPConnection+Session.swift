import Foundation

/// `session/new`・`session/resume` の要求組み立て（両者は同じ `mcpServers`・`systemPrompt` 契約を持つ）。
extension HarnessACPConnection {
  /// `mcpServers` はアダプタの能力で絞り込んだ送信対象（`session/new`・`session/resume` 共通）。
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
        meta["antigravity"] = .object([
          "systemPrompt": .object(["append": .string(options.systemPrompt)])
        ])
      }
    }
    if !meta.isEmpty { params["_meta"] = .object(meta) }
    return params
  }
}
