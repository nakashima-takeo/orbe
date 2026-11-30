import Foundation

/// プロファイルの識別色トークン。
enum BrowserProfileColor: String, CaseIterable, Equatable, Sendable {
  case green
  case blue
  case amber
  case purple
  case pink
  case teal
}

/// ブラウザのプロファイル。Cookie・`localStorage`・MCP 読み取り可否の単位。
/// `id` は `WKWebsiteDataStore(forIdentifier:)` の識別子を兼ねるランダム UUID。
struct BrowserProfile: Identifiable, Equatable, Sendable {
  let id: UUID
  var name: String
  var color: BrowserProfileColor
  var mcpAllowed: Bool
  var position: Int
  let createdAt: Date
}

/// ブラウザスペースの種別。
enum BrowserSpaceKind: String, Equatable, Sendable {
  case free
  case local
}

/// ブラウザスペースのアイコン種別。ローカルスペースは `.local` 固定。
enum BrowserSpaceIcon: String, CaseIterable, Equatable, Sendable {
  case person
  case briefcase
  case search
  case globe
  case code
  case star
  case local
}

/// ブラウザのスペース。全 workspace 共通の自由スペースと、workspace ごとに 1 対 1 対応するローカルスペース。
struct BrowserSpace: Identifiable, Equatable, Sendable {
  let id: UUID
  let kind: BrowserSpaceKind
  let workspaceId: UUID?
  var name: String
  var icon: BrowserSpaceIcon
  var profileId: UUID
  var position: Int
  let createdAt: Date
}

/// タブの配置区分。ローカルスペースでは `.favorite` を持たない。
enum BrowserTabSection: String, CaseIterable, Equatable, Sendable {
  case favorite
  case pinned
  case today

  var sortOrder: Int {
    switch self {
    case .favorite: 0
    case .pinned: 1
    case .today: 2
    }
  }
}

/// ブラウザのタブ 1 枚。
struct BrowserTab: Identifiable, Equatable, Sendable {
  let id: UUID
  let spaceId: UUID
  var section: BrowserTabSection
  var position: Int
  var url: URL?
  var title: String
  let createdAt: Date
  var lastActiveAt: Date
}

/// 手動閉鎖・手動整理で積まれる閉じたタブ履歴 1 件。必ず元のスペースへ復元する。
struct BrowserClosedTab: Identifiable, Equatable, Sendable {
  let id: Int64
  let url: URL
  let title: String
  let originalSpaceId: UUID
  let closedAt: Date
}

/// 現在アクティブなスペース枠の論理表現。
/// `.local` は現在アクティブな workspace のローカルスペースを指す。
enum BrowserActiveSpaceSelection: Equatable, Hashable, Sendable {
  case free(UUID)
  case local
}

/// プロファイル削除後に OS 側の永続 `WKWebsiteDataStore` 削除を待つキュー項目。
struct BrowserPendingStoreRemoval: Equatable, Sendable {
  let storeId: UUID
  let queuedAt: Date
}

/// 表示倍率の定義済み段階と計算（プロファイル×ホスト単位で永続化）。
enum BrowserZoom {
  static let steps: [Int] = [50, 67, 75, 85, 90, 100, 110, 125, 150, 175, 200]
  static let defaultPercent = 100
  static let minPercent = 50
  static let maxPercent = 200

  static func clamp(_ percent: Int) -> Int {
    min(maxPercent, max(minPercent, percent))
  }

  static func stepIn(from current: Int) -> Int {
    steps.first { $0 > current } ?? maxPercent
  }

  static func stepOut(from current: Int) -> Int {
    steps.last { $0 < current } ?? minPercent
  }

  static func pageZoom(for percent: Int) -> Double {
    Double(clamp(percent)) / 100.0
  }
}

/// プロファイル×正規化ホスト（ポート付き）の表示倍率キー。
struct BrowserSiteZoomKey: Hashable, Sendable {
  let profileId: UUID
  let host: String
}

/// 外部ブラウザ自動転送時の本文領域案内カード状態（タブ単位の揮発表示状態）。
struct BrowserHandoffState: Equatable, Sendable {
  let url: URL
  let host: String
  var openedExternally: Bool
  let hasUnderlyingPage: Bool
  var isPendingBackgroundRedirect: Bool
}

/// `BrowserStore` の単一書き込み経路の結果 3 態。
enum BrowserStoreCommitResult<T> {
  case persisted(T)
  case inMemory(T)
  case failed

  var value: T? {
    switch self {
    case .persisted(let value), .inMemory(let value): value
    case .failed: nil
    }
  }

  var didSucceed: Bool {
    if case .failed = self { return false }
    return true
  }

  var didPersist: Bool {
    if case .persisted = self { return true }
    return false
  }
}

extension BrowserStoreCommitResult: Equatable where T: Equatable {}

/// 初回シードで投入された既定自由スペースの初期状態（初回言語選択確定時の未変更同期に使う）。
struct BrowserSeededFreeSpace: Equatable, Sendable {
  let id: UUID
  let key: L10nKey
  let seededName: String
}

/// `BrowserStore` が保持する永続対象メモリスナップショット。
struct BrowserMemory: Equatable {
  private enum DefaultProfileKind: Sendable {
    case personal
    case work
  }

  private struct DefaultFreeSpaceSpec: Sendable {
    let icon: BrowserSpaceIcon
    let key: L10nKey
    let profile: DefaultProfileKind
  }

  struct DefaultSeed: Equatable {
    let memory: BrowserMemory
    let seededFreeSpaces: [BrowserSeededFreeSpace]
  }

  var profiles: [BrowserProfile]
  var spaces: [BrowserSpace]
  var tabs: [BrowserTab]
  var activeTabBySpace: [UUID: UUID]
  var closedTabs: [BrowserClosedTab]
  var activeSpaceSelection: BrowserActiveSpaceSelection
  var sheetRatioBps: Int
  var pendingStoreRemovals: [BrowserPendingStoreRemoval]
  var siteZooms: [BrowserSiteZoomKey: Int] = [:]
  var externalHandoffHosts: Set<String> = []

  private static let defaultFreeSpaceSpecs: [DefaultFreeSpaceSpec] = [
    DefaultFreeSpaceSpec(icon: .person, key: .browserDefaultSpacePersonal, profile: .personal),
    DefaultFreeSpaceSpec(icon: .briefcase, key: .browserDefaultSpaceWork, profile: .work),
    DefaultFreeSpaceSpec(icon: .search, key: .browserDefaultSpaceResearch, profile: .work),
  ]

  /// 初回起動時および DB 利用不可時の既定構成を組む（プロファイル 2 種・自由スペース 3 種・初期選択 `.local`）。
  static func makeDefaultSeed(language: Language, now: Date) -> DefaultSeed {
    let createdAt = BrowserPersistence.storedInstant(now)
    let personal = BrowserProfile(
      id: UUID(), name: "personal", color: .green, mcpAllowed: false, position: 0,
      createdAt: createdAt)
    let work = BrowserProfile(
      id: UUID(), name: "work", color: .blue, mcpAllowed: true, position: 1,
      createdAt: createdAt)
    var freeSpaces: [BrowserSpace] = []
    var seededFreeSpaces: [BrowserSeededFreeSpace] = []
    for (idx, spec) in Self.defaultFreeSpaceSpecs.enumerated() {
      let id = UUID()
      let name = L10n.string(spec.key, language)
      let profileId: UUID =
        switch spec.profile {
        case .personal: personal.id
        case .work: work.id
        }
      freeSpaces.append(
        BrowserSpace(
          id: id, kind: .free, workspaceId: nil, name: name, icon: spec.icon,
          profileId: profileId, position: idx, createdAt: createdAt))
      seededFreeSpaces.append(BrowserSeededFreeSpace(id: id, key: spec.key, seededName: name))
    }
    let memory = BrowserMemory(
      profiles: [personal, work],
      spaces: freeSpaces,
      tabs: [],
      activeTabBySpace: [:],
      closedTabs: [],
      activeSpaceSelection: .local,
      sheetRatioBps: BrowserPersistence.defaultSheetRatioBps,
      pendingStoreRemovals: [],
      siteZooms: [:],
      externalHandoffHosts: [])
    return DefaultSeed(memory: memory, seededFreeSpaces: seededFreeSpaces)
  }
}
