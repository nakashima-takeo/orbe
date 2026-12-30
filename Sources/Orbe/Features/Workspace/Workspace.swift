import Foundation

final class Workspace {
  let id: UUID
  var name: String
  var rootPath: String
  var tabs: [WorkspaceTab] = []
  var activated: Bool { tabs.contains(where: \.activated) }
  var lastUsedAt: Date?
  var settingsOverride: SettingsLayer?
  var lastWorktreeBase: String?

  init(name: String, rootPath: String, id: UUID = UUID()) {
    self.name = name
    self.rootPath = rootPath
    self.id = id
  }
}
