import Foundation
@preconcurrency import OrbeSessionLog

/// ハーネス会話 DB の永続入口。state の `harness/conversations/` フォルダの SQLite DB（`StateDatabase`）を開く。
enum HarnessConversationPersistence {
  static let version: Int32 = 3
  /// v3 はスキーマ不変。`entry_type = "parent-handoff"` を読めない旧版が DB を開かず原本に触れないよう版だけを上げる。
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
  ]

  struct Retention: Equatable, Sendable {
    let maxClosedConversations: Int
    let maxInputHistoryPerCwd: Int

    static let `default` = Retention(
      maxClosedConversations: 100,
      maxInputHistoryPerCwd: 500
    )

    init(maxClosedConversations: Int = 100, maxInputHistoryPerCwd: Int = 500) {
      self.maxClosedConversations = max(0, maxClosedConversations)
      self.maxInputHistoryPerCwd = max(0, maxInputHistoryPerCwd)
    }
  }

  /// テスト専用 seam。`TestIsolation.beginCase()` が `caseDir/harness/conversations` へ無条件設定する。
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

  static func millis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  static func date(_ millis: Int64) -> Date {
    Date(timeIntervalSince1970: Double(millis) / 1000)
  }

  static func storedInstant(_ date: Date) -> Date {
    Self.date(Self.millis(date))
  }

  static func canonicalUUIDString(_ raw: String) -> String? {
    UUID(uuidString: raw)?.uuidString
  }

  static func decodeCanonicalUUID(_ raw: String?) -> UUID? {
    guard let raw, let uuid = UUID(uuidString: raw), raw == uuid.uuidString else { return nil }
    return uuid
  }

  static func isCanonicalUUID(_ raw: String) -> Bool {
    decodeCanonicalUUID(raw) != nil
  }
}

/// 閉鎖済み会話のメタ情報。空文字タイトルは `nil` に正規化し制御文字・Bidi を無害化する。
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
  let role: String?
  let roleSource: HarnessRoleSource?
  let model: String?
  let agentSessionId: String
  let entries: [HarnessEntry]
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

enum HarnessStoreError: Error, LocalizedError, Equatable {
  case databaseUnavailable(String)
  case invalidConversationId(String)
  case conversationNotFound(String)
  case corruptConversation(String)
  case invalidWorkspaceRootPath
  case invalidSyncBatch(String)
  case operationFailed(String)

  var errorDescription: String? {
    switch self {
    case .databaseUnavailable(let reason):
      "会話データベースを利用できません: \(reason)"
    case .invalidConversationId(let id):
      "会話 ID が不正です: \(id)"
    case .conversationNotFound(let id):
      "会話が見つかりません: \(id)"
    case .corruptConversation(let id):
      "会話データが破損しているため読み込めません: \(id)"
    case .invalidWorkspaceRootPath:
      "workspace のルートパスが空です。"
    case .invalidSyncBatch(let detail):
      "同期バッチの構造が不正です: \(detail)"
    case .operationFailed(let detail):
      "会話データベースの操作に失敗しました: \(detail)"
    }
  }
}
