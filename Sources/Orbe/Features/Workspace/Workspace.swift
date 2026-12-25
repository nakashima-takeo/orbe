import Foundation

final class Workspace {
  let id: UUID
  var name: String
  var rootPath: String
  var tabs: [WorkspaceTab] = []
  var selection: Selection = .empty
  var selectedTab: WorkspaceTab? {
    if case .tab(let tab) = selection { return tab }
    return nil
  }
  var selectedTabIndex: Int? {
    selectedTab.flatMap { tab in tabs.firstIndex { $0 === tab } }
  }
  var groups: [TabGroup] {
    var seen = Set<ObjectIdentifier>()
    return tabs.compactMap { seen.insert(ObjectIdentifier($0.group)).inserted ? $0.group : nil }
  }
  var activated: Bool { tabs.contains(where: \.activated) }
  var lastUsedAt: Date?
  var settingsOverride: SettingsLayer?
  var lastWorktreeBase: String?

  enum Selection: Equatable {
    case empty
    case tab(WorkspaceTab)

    static func == (a: Selection, b: Selection) -> Bool {
      switch (a, b) {
      case (.empty, .empty): return true
      case (.tab(let x), .tab(let y)): return x === y
      default: return false
      }
    }
  }

  init(name: String, rootPath: String, id: UUID = UUID()) {
    self.name = name
    self.rootPath = rootPath
    self.id = id
  }
}
