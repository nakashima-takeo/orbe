import Foundation

extension SessionController {
  func leadingTab(ofKey key: String, in ws: Workspace, excluding: WorkspaceTab? = nil)
    -> WorkspaceTab?
  {
    store.allTabs(in: ws).first { $0 !== excluding && $0.groupKey == key }
  }

  func group(forKey key: String, in ws: Workspace, excluding: WorkspaceTab? = nil) -> TabGroup? {
    leadingTab(ofKey: key, in: ws, excluding: excluding)?.group
  }

  func group(for cwd: String, in ws: Workspace) -> TabGroup {
    let key = GitWorktreeRoot.root(of: cwd)
    return group(forKey: key, in: ws) ?? TabGroup(key: key)
  }
}
