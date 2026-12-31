import Foundation

extension AgentSentMessageReader {
  private static let agyInputMarker = Array("\"USER_INPUT\"".utf8)

  func readAgy(sessionId: String) -> AgentRecordLookup<SentMessages> {
    let transcript = roots.agyBrainDir.appendingPathComponent(
      "\(sessionId)/.system_generated/logs/transcript.jsonl")
    let messages = agyMessages[sessionId, default: AgentRecordFileCache()]
      .value(at: transcript.path, load: Self.scanAgyTranscript)
    guard case .found(let messages) = messages else { return .unavailable }
    return SentMessages(messages).map(AgentRecordLookup.found) ?? .absent
  }

  private static func scanAgyTranscript(at path: String)
    -> AgentRecordFile.Contents<[SentMessages.Message]>
  {
    let decoder = JSONDecoder()
    var messages: [SentMessages.Message] = []
    return AgentRecordFile.scanLines(at: path, containing: agyInputMarker) { line in
      guard let row = try? decoder.decode(AgyInputRow.self, from: line), row.type == "USER_INPUT",
        let sentAt = try? Date(row.createdAt, strategy: .iso8601),
        let message = SentMessages.Message(request(in: row.content), sentAt: sentAt)
      else { return }
      messages.append(message)
    }.map { messages }
  }

  private static func request(in content: String) -> String {
    guard let open = content.range(of: "<USER_REQUEST>") else { return content }
    let body = content[open.upperBound...]
    let close = body.range(of: "</USER_REQUEST>")?.lowerBound ?? body.endIndex
    return String(body[..<close])
  }
}

private struct AgyInputRow: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type
    case createdAt = "created_at"
    case content
  }

  let type: String
  let createdAt: String
  let content: String
}
