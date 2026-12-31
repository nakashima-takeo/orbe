import Foundation
import OrbeTerminalWire

extension HarnessConversationDatabase {
  private static let unreadTool = HarnessEntry.tool(
    HarnessToolEntry(id: "", title: "", kind: nil, status: .completed, content: [], output: ""))

  @MainActor
  func lastExchange(conversationId: String) throws -> LastExchange {
    let rows = try db.prepare(
      """
      SELECT entry_type, CASE entry_type WHEN 'tool' THEN NULL ELSE payload_json END
      FROM entries
      WHERE conversation_id = ? AND session_id = 's1'
        AND entry_type NOT IN ('thought', 'tool-content')
      ORDER BY seq DESC
      """)
    try rows.bind([.text(conversationId)])
    var exchange = LastExchange()
    var body: [HarnessEntry] = []
    var isCompleted = false
    while exchange.prompt == nil || exchange.response == nil, try rows.step() {
      switch try lastExchangeEntry(in: rows, of: conversationId) {
      case .outcome(let outcome):
        body = []
        isCompleted = if case .completed = outcome { true } else { false }
      case .cancelled:
        (body, isCompleted) = ([], false)
      case .delivered(let items, _):
        if isCompleted, exchange.response == nil {
          exchange.response = Passage(HarnessHandoffContext.finalResponse(of: body.reversed()))
          if exchange.response != nil, exchange.prompt == nil { exchange.relation = .answer }
        }
        if exchange.prompt == nil {
          exchange.prompt = items.last { $0.kind == .human || $0.kind == .skill }
            .flatMap { Passage($0.shown) }
        }
        (body, isCompleted) = ([], false)
      case let entry:
        body.append(entry)
      }
    }
    if exchange.prompt == nil { exchange.relation = .earlier }
    return exchange
  }

  private func lastExchangeEntry(
    in row: SQLiteStatement, of conversationId: String
  ) throws -> HarnessEntry {
    if row.text(at: 0) == Self.unreadTool.entryType { return Self.unreadTool }
    guard let payload = row.text(at: 1),
      let entry = try? decoder.decode(HarnessEntry.self, from: Data(payload.utf8))
    else { throw HarnessStoreError.corruptConversation(conversationId) }
    return entry
  }
}
