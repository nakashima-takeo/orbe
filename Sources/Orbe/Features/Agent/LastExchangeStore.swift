import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import SQLite3
import os

final class LastExchangeStore {
  struct Unavailable: Error, CustomStringConvertible {
    let description: String
  }

  private static let version: Int32 = 1
  private static let schema = """
    CREATE TABLE exchanges (
      command TEXT NOT NULL CHECK (length(command) > 0),
      session_id TEXT NOT NULL CHECK (length(session_id) > 0),
      prompt TEXT,
      is_prompt_truncated INTEGER NOT NULL CHECK (is_prompt_truncated IN (0, 1)),
      response TEXT,
      is_response_truncated INTEGER NOT NULL CHECK (is_response_truncated IN (0, 1)),
      relation TEXT NOT NULL CHECK (relation IN ('earlier', 'undecided', 'answer')),
      prompt_turn TEXT,
      latest_turn TEXT,
      is_prompt_added_to_running_turn INTEGER NOT NULL
        CHECK (is_prompt_added_to_running_turn IN (0, 1)),
      PRIMARY KEY (command, session_id)
    ) STRICT;
    """

  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    folderOverride ?? StateDir.base()?.appendingPathComponent("last-exchanges", isDirectory: true)
  }

  private var opening: StateDatabase.Opening<Void>

  init() {
    opening =
      Self.folder.map {
        StateDatabase.open(folder: $0, version: Self.version, schema: Self.schema) { _ in }
      } ?? .refused("cannot be located: the state folder is unknown")
  }

  func exchange(of conversation: SessionEvent.Agent) throws -> LastExchange? {
    try use { try Self.load(conversation, from: $0) }
  }

  func record(_ reports: [ExchangeReport]) {
    write { database in
      for (conversation, reports) in Dictionary(grouping: reports, by: \.conversation) {
        let saved = try Self.load(conversation, from: database) ?? LastExchange()
        var exchange = saved
        for report in reports { exchange.apply(report.content) }
        if exchange != saved { try Self.save(exchange, of: conversation, to: database) }
      }
    }
  }

  func remove(_ conversations: Set<SessionEvent.Agent>) {
    guard !conversations.isEmpty else { return }
    write { try Self.delete(conversations, from: $0) }
  }

  func removeAll(except conversations: Set<SessionEvent.Agent>) {
    write { database in
      let saved = try database.select("SELECT command, session_id FROM exchanges", []) { row in
        guard let command = row.text(at: 0), let sessionId = row.text(at: 1),
          let conversation = SessionEvent.Agent(command: command, sessionId: sessionId)
        else { throw Self.corrupt("invalid conversation") }
        return conversation
      }
      try Self.delete(Set(saved).subtracting(conversations), from: database)
    }
  }

  private func write(_ change: (SQLiteDatabase) throws -> Void) {
    guard opening.opened != nil else { return }
    do {
      try use { database in try database.transaction { try change(database) } }
    } catch {
      Log.agent.error(
        """
        failed to write last exchanges: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  private func use<Value>(_ body: (SQLiteDatabase) throws -> Value) throws -> Value {
    switch opening {
    case .refused(let reason): throw Unavailable(description: "the database \(reason)")
    case .opened(let opened):
      do { return try body(opened.database) } catch let error as SQLiteError where error.isBroken {
        let reason = "broke while running: \(error)"
        Log.agent.error(
          """
          last exchange database broken: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
        opening = .refused(reason)
        throw Unavailable(description: "the database \(reason)")
      }
    }
  }
}

extension LastExchangeStore {
  private static func load(
    _ conversation: SessionEvent.Agent, from database: SQLiteDatabase
  ) throws -> LastExchange? {
    try database.select(
      """
      SELECT prompt, is_prompt_truncated, response, is_response_truncated, relation, prompt_turn,
        latest_turn, is_prompt_added_to_running_turn
      FROM exchanges WHERE command = ? AND session_id = ?
      """, [.text(conversation.command), .text(conversation.sessionId)]
    ) { row in
      guard let relation = row.text(at: 4).flatMap(LastExchange.Relation.init(rawValue:)) else {
        throw corrupt("invalid relation")
      }
      return LastExchange(
        prompt: row.text(at: 0).flatMap { Passage($0, truncated: row.int(at: 1) == 1) },
        response: row.text(at: 2).flatMap { Passage($0, truncated: row.int(at: 3) == 1) },
        relation: relation, promptTurn: row.text(at: 5), latestTurn: row.text(at: 6),
        isPromptAddedToRunningTurn: row.int(at: 7) == 1)
    }.first
  }

  private static func save(
    _ exchange: LastExchange, of conversation: SessionEvent.Agent, to database: SQLiteDatabase
  ) throws {
    try database.run(
      """
      INSERT OR REPLACE INTO exchanges (
        command, session_id, prompt, is_prompt_truncated, response, is_response_truncated,
        relation, prompt_turn, latest_turn, is_prompt_added_to_running_turn)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      """,
      [
        .text(conversation.command), .text(conversation.sessionId),
        .optional(exchange.prompt?.text), .bool(exchange.prompt?.truncated == true),
        .optional(exchange.response?.text), .bool(exchange.response?.truncated == true),
        .text(exchange.relation.rawValue), .optional(exchange.promptTurn),
        .optional(exchange.latestTurn), .bool(exchange.isPromptAddedToRunningTurn),
      ])
  }

  private static func delete(
    _ conversations: Set<SessionEvent.Agent>, from database: SQLiteDatabase
  ) throws {
    for conversation in conversations {
      try database.run(
        "DELETE FROM exchanges WHERE command = ? AND session_id = ?",
        [.text(conversation.command), .text(conversation.sessionId)])
    }
  }

  private static func corrupt(_ message: String) -> SQLiteError {
    SQLiteError(code: SQLITE_CORRUPT, message: message)
  }
}
