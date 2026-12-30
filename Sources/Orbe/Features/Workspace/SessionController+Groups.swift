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

  func moveToGroup(_ tab: WorkspaceTab, key: String) {
    guard let ws = store.workspaceIndex(of: tab).map({ workspaces[$0] }) else { return }
    let old = tab.group
    let dest = group(forKey: key, in: ws, excluding: tab)
    if store.allTabs(in: ws).contains(where: { $0 !== tab && $0.group === old }) {
      tab.group = dest ?? TabGroup(key: key)
    } else if let dest {
      onChange?(.groupsMerging(from: old, into: dest))
      // 画面があれば、面が一覧ごと引き継いでいて、ここで足すものは無い。
      dest.addDocuments(of: old)
      tab.group = dest
    } else {
      old.rekey(key)
      onChange?(.groupRekeyed(old))
    }
  }
}
