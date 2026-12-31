import Foundation

struct AgyInputs {
  fileprivate(set) var messages: [SentMessages.Message] = []
  fileprivate(set) var hasUnreadableLine = false
}

extension AgentSentMessageReader {
  private static let agyInputMarker = Array("\"USER_INPUT\"".utf8)

  func readAgy(sessionId: String) -> AgentRecordLookup<SentMessages> {
    let transcript = roots.agyBrainDir.appendingPathComponent(
      "\(sessionId)/.system_generated/logs/transcript_full.jsonl")
    let inputs = agyInputs[sessionId, default: AgentRecordFileCache()]
      .value(at: transcript.path, load: Self.scanAgyTranscript)
    guard case .found(let inputs) = inputs else { return .unavailable }
    if let sent = SentMessages(inputs.messages) { return .found(sent) }
    return inputs.hasUnreadableLine ? .unavailable : .absent
  }

  private static func scanAgyTranscript(at path: String) -> AgentRecordFile.Contents<AgyInputs> {
    let decoder = JSONDecoder()
    var inputs = AgyInputs()
    let scanned = AgentRecordFile.scanLines(at: path, containing: agyInputMarker) { line in
      switch try? decoder.decode(AgyRow.self, from: line) {
      case .input(let content, let sentAt):
        if let message = SentMessages.Message(request(in: content), sentAt: sentAt) {
          inputs.messages.append(message)
        }
      case .other: break
      case nil: inputs.hasUnreadableLine = true
      }
    }
    if case .loaded(let stamp, _) = scanned, stamp.size > 0, inputs.messages.isEmpty,
      !isReadable(AgentRecordFile.readFirstLine(at: path), by: decoder)
    {
      inputs.hasUnreadableLine = true
    }
    return scanned.map { inputs }
  }

  private static func isReadable(_ line: Data?, by decoder: JSONDecoder) -> Bool {
    line.map { (try? decoder.decode(AgyRow.self, from: $0)) != nil } ?? false
  }

  private static func request(in content: String) -> String {
    guard let open = content.range(of: "<USER_REQUEST>") else { return content }
    let body = content[open.upperBound...]
    let close = body.range(of: "</USER_REQUEST>")?.lowerBound ?? body.endIndex
    return String(body[..<close])
  }
}

private enum AgyRow: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type
    case createdAt = "created_at"
    case content
  }

  case input(content: String, sentAt: Date)
  case other

  init(from decoder: Decoder) throws {
    let row = try decoder.container(keyedBy: CodingKeys.self)
    guard try row.decode(String.self, forKey: .type) == "USER_INPUT" else {
      self = .other
      return
    }
    self = .input(
      content: try row.decode(String.self, forKey: .content),
      sentAt: try Date(row.decode(String.self, forKey: .createdAt), strategy: .iso8601))
  }
}
