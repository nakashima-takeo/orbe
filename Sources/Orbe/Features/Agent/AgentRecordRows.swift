import Foundation

struct AgentRecordRows<Value> {
  let bySession: [String: Value]
  private let unreadableLines: [UInt8]

  init<Row: Decodable>(
    _ data: Data, as type: Row.Type, _ body: (Row, inout [String: Value]) -> Void
  ) {
    var bySession: [String: Value] = [:]
    unreadableLines = AgentRecordFile.decodeLines(of: data, as: type) { body($0, &bySession) }
    self.bySession = bySession
  }

  func hasUnreadableLine(of sessionId: String) -> Bool {
    AgentRecordFile.firstIndex(of: Array(sessionId.utf8), in: unreadableLines[...]) != nil
  }
}
