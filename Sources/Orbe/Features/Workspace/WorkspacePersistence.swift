import Foundation
import OrbeEditorCore
import OrbeSessionLog
import os

struct WorkspacesFile: Codable, Equatable {
  var version: Int
  var activeWorkspace: Int
  var workspaces: [WorkspaceState]
  var windowSize: WindowSize?
  var homeWorkspaceId: UUID?
  var homeSelected: Bool?

  enum CodingKeys: String, CodingKey {
    case version, activeWorkspace, workspaces, windowSize, homeWorkspaceId, homeSelected
  }

  init(
    version: Int, activeWorkspace: Int, workspaces: [WorkspaceState],
    windowSize: WindowSize? = nil, homeWorkspaceId: UUID? = nil, homeSelected: Bool? = nil
  ) {
    self.version = version
    self.activeWorkspace = activeWorkspace
    self.workspaces = workspaces
    self.windowSize = windowSize
    self.homeWorkspaceId = homeWorkspaceId
    self.homeSelected = homeSelected
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    activeWorkspace = try c.decode(Int.self, forKey: .activeWorkspace)
    workspaces = try c.decode([WorkspaceState].self, forKey: .workspaces)
    windowSize = try c.decodeIfPresent(WindowSize.self, forKey: .windowSize)
    homeWorkspaceId = try? c.decodeIfPresent(UUID.self, forKey: .homeWorkspaceId)
    homeSelected = try? c.decodeIfPresent(Bool.self, forKey: .homeSelected)
  }
}

struct WindowSize: Codable, Equatable {
  var width: Double
  var height: Double
}

struct WorkspaceState: Codable, Equatable {
  var name: String
  var rootPath: String
  var activeTab: Int
  var tabs: [TabState]
  var groups: [GroupState]
  var lastUsedAt: Date?
  var settingsOverride: SettingsLayer?
  var lastWorktreeBase: String?
  var id: UUID

  enum CodingKeys: String, CodingKey, CaseIterable {
    case name, rootPath, activeTab, tabs, groups, lastUsedAt, settingsOverride, lastWorktreeBase
    case id = "persistentId"
  }

  init(
    name: String, rootPath: String, activeTab: Int, tabs: [TabState], groups: [GroupState] = [],
    lastUsedAt: Date? = nil, settingsOverride: SettingsLayer? = nil,
    lastWorktreeBase: String? = nil, id: UUID = UUID()
  ) {
    self.name = name
    self.rootPath = rootPath
    self.activeTab = activeTab
    self.tabs = tabs
    self.groups = groups
    self.lastUsedAt = lastUsedAt
    self.settingsOverride = settingsOverride
    self.lastWorktreeBase = lastWorktreeBase
    self.id = id
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    rootPath = try c.decode(String.self, forKey: .rootPath)
    activeTab = try c.decode(Int.self, forKey: .activeTab)
    tabs = try c.decode([TabState].self, forKey: .tabs)
    groups =
      (try? c.decodeIfPresent([Lenient<GroupState>].self, forKey: .groups))?.compactMap(\.value)
      ?? []
    lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    let layer = (try? c.decode(SettingsLayer.self, forKey: .settingsOverride))?
      .strippingGlobalOnly()
    settingsOverride = layer.flatMap { $0.isEmpty ? nil : $0 }
    lastWorktreeBase = try? c.decodeIfPresent(String.self, forKey: .lastWorktreeBase)
    id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
  }
}

private struct Lenient<Value: Decodable>: Decodable {
  let value: Value?

  init(from decoder: Decoder) throws {
    value = try? Value(from: decoder)
  }
}

struct EditorState: Codable, Equatable {
  var documents: OpenDocuments?
  var screen: EditorScreen?
  var search: SearchQuery

  struct OpenDocuments: Equatable {
    var open: [String]
    var active: String
    var preview: String?

    func merging(_ other: OpenDocuments) -> OpenDocuments {
      OpenDocuments(
        open: open + other.open.filter { !open.contains($0) }, active: active,
        preview: preview ?? other.preview)
    }

    func moved(by move: PathMove) -> OpenDocuments {
      func moved(_ path: String) -> String {
        move.destination(of: GitWorktreeRoot.normalizedPath(evenIfMissing: path)) ?? path
      }
      return OpenDocuments(
        open: open.map(moved), active: moved(active), preview: preview.map(moved))
    }
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case open, active, preview, screen, search
  }

  init(
    documents: OpenDocuments? = nil, screen: EditorScreen? = nil,
    search: SearchQuery = SearchQuery()
  ) {
    self.documents = documents
    self.screen = screen
    self.search = search
  }

  var isEmpty: Bool { documents == nil && screen == nil && search == SearchQuery() }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let open = try? c.decode([String].self, forKey: .open), !open.isEmpty,
      let active = try? c.decode(String.self, forKey: .active)
    {
      documents = OpenDocuments(
        open: open, active: active, preview: try? c.decodeIfPresent(String.self, forKey: .preview))
    }
    screen = (try? c.decodeIfPresent(String.self, forKey: .screen)).flatMap(EditorScreen.init)
    search = (try? c.decodeIfPresent(SearchQuery.self, forKey: .search)) ?? SearchQuery()
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    if let documents {
      try c.encode(documents.open, forKey: .open)
      try c.encode(documents.active, forKey: .active)
      try c.encodeIfPresent(documents.preview, forKey: .preview)
    }
    try c.encodeIfPresent(screen?.rawValue, forKey: .screen)
    if search != SearchQuery() { try c.encode(search, forKey: .search) }
  }
}

struct GroupState: Codable, Equatable {
  var root: String
  var editor: EditorState

  enum CodingKeys: String, CodingKey, CaseIterable {
    case root, editor
  }

  init(root: String, editor: EditorState) {
    self.root = root
    self.editor = editor
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    root = try c.decode(String.self, forKey: .root)
    editor = try c.decode(EditorState.self, forKey: .editor)
    guard !editor.isEmpty else {
      throw DecodingError.dataCorruptedError(
        forKey: .editor, in: c, debugDescription: "empty editor state")
    }
  }
}

struct AgentSession: Codable, Equatable {
  var command: String
  private(set) var sessionId: String?

  enum CodingKeys: String, CodingKey {
    case command, sessionId
  }

  init(command: String, sessionId: String?) {
    self.command = command
    self.sessionId = Self.sanitized(sessionId)
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    command = try c.decode(String.self, forKey: .command)
    sessionId = Self.sanitized(try c.decodeIfPresent(String.self, forKey: .sessionId))
  }

  static func sanitized(_ sessionId: String?) -> String? {
    sessionId.flatMap { AgentSessionId.isSafe($0) ? $0 : nil }
  }
}

enum WorkspacePersistence {
  static let version = 5

  static var fileURLOverride: URL?

  private static var quarantine = StateFileQuarantine()

  static var fileURL: URL? {
    if let override = fileURLOverride { return override }
    return StateDir.base()?.appendingPathComponent("workspaces.json")
  }

  enum LoadOutcome: Equatable {
    case loaded(WorkspacesFile)
    case absentOrEmpty
    case unusable

    var file: WorkspacesFile? {
      if case .loaded(let file) = self { return file }
      return nil
    }
  }

  static func loadOutcome() -> LoadOutcome {
    quarantine.reset()
    guard let url = fileURL else { return .absentOrEmpty }
    guard FileManager.default.fileExists(atPath: url.path) else { return .absentOrEmpty }
    guard let data = try? Data(contentsOf: url), let file = decode(data) else {
      quarantine.quarantine(url)
      return .unusable
    }
    guard !file.workspaces.isEmpty else { return .absentOrEmpty }
    return .loaded(file)
  }

  static func load() -> WorkspacesFile? { loadOutcome().file }

  private struct VersionProbe: Decodable {
    let version: Int
  }

  private static func decode(_ data: Data) -> WorkspacesFile? {
    guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else { return nil }
    switch probe.version {
    case version: return try? JSONDecoder().decode(WorkspacesFile.self, from: data)
    case 4: return loadV4(data)
    case 2, 3: return loadLegacy(data)
    default: return nil
    }
  }

  private static func loadV4(_ data: Data) -> WorkspacesFile? {
    let decoder = JSONDecoder()
    decoder.userInfo[TabState.legacyV4UserInfoKey] = true
    guard var file = try? decoder.decode(WorkspacesFile.self, from: data) else { return nil }
    file.version = version
    return file
  }

  @discardableResult
  static func save(_ file: WorkspacesFile) -> Bool {
    guard let url = fileURL, quarantine.permitsWrite(to: url) else { return false }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      try enc.encode(file).write(to: url, options: .atomic)
      return true
    } catch {
      Log.state.error(
        """
        failed to save workspaces: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return false
    }
  }
}

extension WorkspaceState {
  func groupStates(keys: [String]) -> [String: GroupState] {
    let wanted = Set(keys)
    var states: [String: GroupState] = [:]
    for group in groups where wanted.contains(group.root) && states[group.root] == nil {
      states[group.root] = group
    }
    return states
  }
}
