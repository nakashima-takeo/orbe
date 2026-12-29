@testable import Orbe

extension WindowController {
  var regularWorkspaces: [Workspace] {
    workspaces.indices.filter { !store.isHome($0) }.map { workspaces[$0] }
  }
}
