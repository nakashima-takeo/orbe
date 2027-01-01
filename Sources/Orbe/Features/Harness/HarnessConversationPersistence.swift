import Foundation
@preconcurrency import OrbeSessionLog

enum HarnessConversationPersistence {
  static let version: Int32 = 12
  static let migrations: [StateDatabase.Migration] = [
    StateDatabase.Migration(from: 1) { db in
      try db.exec(
        """
        ALTER TABLE conversations
          ADD COLUMN approval_policy TEXT NOT NULL DEFAULT 'auto'
          CHECK (approval_policy IN ('ask', 'auto', 'never'));
        """)
    },
    StateDatabase.Migration(from: 2) { _ in },
    StateDatabase.Migration(from: 3) { db in
      try db.exec(
        """
        CREATE TABLE sessions_v4 (
          conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
          id TEXT NOT NULL CHECK (length(id) > 0),
          seq INTEGER NOT NULL CHECK (seq >= 1),
          kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
          parent_id TEXT,
          role TEXT,
          role_source TEXT CHECK (role_source IN ('user', 'repository')),
          model TEXT,
          agent_session_id TEXT NOT NULL CHECK (length(agent_session_id) > 0),
          auto_fallback_disabled INTEGER NOT NULL DEFAULT 0
            CHECK (auto_fallback_disabled IN (0, 1)),
          PRIMARY KEY (conversation_id, id),
          UNIQUE (conversation_id, seq),
          FOREIGN KEY (conversation_id, parent_id)
            REFERENCES sessions(conversation_id, id) ON DELETE CASCADE,
          CHECK ((id = 's1') = (parent_id IS NULL)),
          CHECK (parent_id IS NULL OR parent_id <> id),
          CHECK (
            (parent_id IS NULL AND role IS NULL AND role_source IS NULL)
            OR (
              parent_id IS NOT NULL
              AND (
                (role IS NULL AND role_source IS NULL)
                OR (role IS NOT NULL AND length(role) > 0 AND role_source IS NOT NULL)
              )
            )
          ),
          CHECK (parent_id IS NOT NULL OR auto_fallback_disabled = 0)
        );
        INSERT INTO sessions_v4 (
          conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id,
          auto_fallback_disabled
        )
        SELECT conversation_id, id, seq, kind, parent_id, role, role_source, model,
          agent_session_id, 0
        FROM sessions;
        DROP TABLE sessions;
        ALTER TABLE sessions_v4 RENAME TO sessions;
        """)
    },
    StateDatabase.Migration(from: 4) { db in
      try db.exec(
        """
        CREATE TABLE stashes (
          conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
          seq INTEGER NOT NULL CHECK (seq >= 1),
          text TEXT NOT NULL CHECK (length(text) > 0),
          PRIMARY KEY (conversation_id, seq)
        );
        """)
    },
    StateDatabase.Migration(from: 5) { db in
      try db.exec(
        """
        ALTER TABLE conversations
          ADD COLUMN origin TEXT NOT NULL DEFAULT 'manual'
          CHECK (origin IN ('manual', 'job'));
        CREATE TABLE sessions_v6 (
          conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
          id TEXT NOT NULL CHECK (length(id) > 0),
          seq INTEGER NOT NULL CHECK (seq >= 1),
          kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
          parent_id TEXT,
          role TEXT,
          role_source TEXT CHECK (role_source IN ('user', 'repository')),
          model TEXT,
          agent_session_id TEXT NOT NULL CHECK (length(agent_session_id) > 0),
          auto_fallback_disabled INTEGER NOT NULL DEFAULT 0
            CHECK (auto_fallback_disabled IN (0, 1)),
          PRIMARY KEY (conversation_id, id),
          UNIQUE (conversation_id, seq),
          FOREIGN KEY (conversation_id, parent_id)
            REFERENCES sessions(conversation_id, id) ON DELETE CASCADE,
          CHECK ((id = 's1') = (parent_id IS NULL)),
          CHECK (parent_id IS NULL OR parent_id <> id),
          CHECK (
            (role IS NULL AND role_source IS NULL)
            OR (role IS NOT NULL AND length(role) > 0 AND role_source IS NOT NULL)
          )
        );
        INSERT INTO sessions_v6 (
          conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id,
          auto_fallback_disabled
        )
        SELECT conversation_id, id, seq, kind, parent_id, role, role_source, model,
          agent_session_id, auto_fallback_disabled
        FROM sessions;
        DROP TABLE sessions;
        ALTER TABLE sessions_v6 RENAME TO sessions;
        """)
    },
    StateDatabase.Migration(from: 6) { db in
      try db.exec(
        """
        CREATE TABLE cli_commands (
          kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
          cwd TEXT NOT NULL,
          commands_json TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (kind, cwd)
        );
        """)
    },
    StateDatabase.Migration(from: 7) { db in
      if try db.prepare("PRAGMA foreign_key_check(stashes)").step() {
        throw HarnessConversationDatabase.corrupt("foreign_key_check failed in stashes")
      }
      try db.exec(
        """
        CREATE TABLE stashes_v8 (
          conversation_id TEXT NOT NULL,
          seq INTEGER NOT NULL CHECK (seq >= 1),
          text TEXT NOT NULL CHECK (length(text) > 0),
          PRIMARY KEY (conversation_id, seq)
        );
        INSERT INTO stashes_v8 (conversation_id, seq, text)
        SELECT conversation_id, seq, text FROM stashes;
        DROP TABLE stashes;
        ALTER TABLE stashes_v8 RENAME TO stashes;

        CREATE TABLE home_stashes (
          seq INTEGER NOT NULL PRIMARY KEY CHECK (seq >= 1),
          text TEXT NOT NULL CHECK (length(text) > 0)
        );

        CREATE TABLE composer_drafts (
          conversation_id TEXT PRIMARY KEY,
          text TEXT NOT NULL CHECK (length(text) > 0)
        );

        CREATE TABLE home_composer_draft (
          singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
          text TEXT NOT NULL CHECK (length(text) > 0)
        );
        """)
    },
    StateDatabase.Migration(from: 8) { db in
      try db.exec(
        """
        ALTER TABLE sessions
          ADD COLUMN effort TEXT CHECK (effort IS NULL OR length(effort) > 0);
        CREATE TABLE effort_candidates (
          kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
          model TEXT NOT NULL CHECK (length(model) > 0),
          options_json TEXT NOT NULL,
          recommended TEXT,
          is_fetched INTEGER NOT NULL CHECK (is_fetched IN (0, 1)),
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (kind, model)
        );
        """)
    },
    migrationV10,
    StateDatabase.Migration(from: 10) { _ in },
    migrationV12,
  ]

  struct Retention: Equatable, Sendable {
    let maxClosedConversations: Int
    let maxInputHistoryPerCwd: Int
    let maxCLICommandLists: Int

    static let `default` = Retention(
      maxClosedConversations: 100,
      maxInputHistoryPerCwd: 500,
      maxCLICommandLists: 100
    )

    init(
      maxClosedConversations: Int = 100,
      maxInputHistoryPerCwd: Int = 500,
      maxCLICommandLists: Int = 100
    ) {
      self.maxClosedConversations = max(0, maxClosedConversations)
      self.maxInputHistoryPerCwd = max(0, maxInputHistoryPerCwd)
      self.maxCLICommandLists = max(0, maxCLICommandLists)
    }
  }

  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    if let override = folderOverride { return override }
    return StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("conversations", isDirectory: true)
  }

  enum Opening {
    case opened(HarnessConversationDatabase.Opened)
    case refused(String)
  }

  static func open(folder: URL? = nil) -> Opening {
    guard let target = folder ?? Self.folder else {
      return .refused("harness conversation database is unavailable: the state folder is unknown")
    }
    switch StateDatabase.open(
      folder: target,
      version: version,
      schema: HarnessConversationDatabase.schema,
      migrations: migrations,
      read: { try HarnessConversationDatabase.verifyAndLoadInitial($0) }
    ) {
    case .opened(let opened):
      return .opened(
        HarnessConversationDatabase.Opened(
          database: HarnessConversationDatabase(opened.database),
          modelCaches: opened.contents
        )
      )
    case .refused(let reason):
      return .refused("harness conversation database is unavailable: the database \(reason)")
    }
  }

  static func storedInstant(_ date: Date) -> Date {
    Date(millisSince1970: date.millisSince1970)
  }

  static func canonicalUUIDString(_ raw: String) -> String? {
    UUID(uuidString: raw)?.uuidString
  }

  static func isCanonicalUUID(_ raw: String) -> Bool {
    UUID(canonical: raw) != nil
  }
}

enum HarnessConversationScope: Hashable, Sendable {
  case conversation(UUID)
  case home
}

enum HarnessConversationOrigin: String, Equatable, Sendable {
  case manual
  case job
}

struct HarnessConversationClosure: Equatable, Sendable {
  let closedAt: Date
  let origin: SessionEvent.CloseOrigin
  let title: String?

  init(
    closedAt: Date = Date(),
    origin: SessionEvent.CloseOrigin,
    title: String? = nil
  ) {
    self.closedAt = HarnessConversationPersistence.storedInstant(closedAt)
    self.origin = origin
    self.title = HarnessTextSanitizer.sanitizeOptionalTitle(title)
  }
}

struct HarnessConversationSummary: Equatable, Sendable {
  let id: String
  let cwd: String
  let workspaceId: UUID
  let workspaceRootPath: String
  let title: String
  let rootKind: HarnessAgentKind
  let rootModel: String?
  let createdAt: Date
  let updatedAt: Date
  let closure: HarnessConversationClosure?
}

struct HarnessSavedSession: Equatable, Sendable {
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let model: String?
  let effort: String?
  let agentSessionId: String
  let autoFallbackDisabled: Bool
  let entries: [HarnessEntry]

  init(
    id: String,
    seq: Int,
    kind: HarnessAgentKind,
    parentId: String?,
    agent: String?,
    agentSource: HarnessExtensionSource?,
    model: String?,
    effort: String? = nil,
    agentSessionId: String,
    autoFallbackDisabled: Bool = false,
    entries: [HarnessEntry]
  ) {
    self.id = id
    self.seq = seq
    self.kind = kind
    self.parentId = parentId
    self.agent = agent
    self.agentSource = agentSource
    self.model = model
    self.effort = effort
    self.agentSessionId = agentSessionId
    self.autoFallbackDisabled = autoFallbackDisabled
    self.entries = entries
  }

  var effortChoice: HarnessEffortChoice? {
    guard let model, let effort else { return nil }
    return HarnessEffortChoice(kind: kind, model: model, effort: effort)
  }
}

struct HarnessSavedConversation: Equatable, Sendable {
  let id: String
  let cwd: String
  let workspaceId: UUID
  let workspaceRootPath: String
  let title: String
  let createdAt: Date
  let updatedAt: Date
  let closure: HarnessConversationClosure?
  let approvalPolicy: HarnessApprovalPolicy
  let origin: HarnessConversationOrigin
  let nextTurnModel: HarnessNextTurnModel?
  let sessions: [HarnessSavedSession]

  init(
    id: String,
    cwd: String,
    workspaceId: UUID,
    workspaceRootPath: String,
    title: String,
    createdAt: Date,
    updatedAt: Date,
    closure: HarnessConversationClosure?,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    origin: HarnessConversationOrigin = .manual,
    nextTurnModel: HarnessNextTurnModel? = nil,
    sessions: [HarnessSavedSession]
  ) {
    self.id = id
    self.cwd = cwd
    self.workspaceId = workspaceId
    self.workspaceRootPath = workspaceRootPath
    self.title = title
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.closure = closure
    self.approvalPolicy = approvalPolicy
    self.origin = origin
    self.nextTurnModel = nextTurnModel
    self.sessions = sessions
  }
}

struct HarnessModelCacheRecord: Equatable, Sendable {
  let kind: HarnessAgentKind
  let choice: HarnessModelChoice
  let updatedAt: Date
}

struct HarnessInputHistoryItem: Equatable, Sendable {
  let id: Int64
  let cwd: String
  let text: String
  let createdAt: Date
}
