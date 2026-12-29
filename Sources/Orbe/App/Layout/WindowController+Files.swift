import AppKit

extension WindowController {
  private var allGroups: [TabGroup] { workspaces.flatMap(store.groups(in:)) }

  func rename(_ move: PathMove) -> Bool {
    var plans: [(group: TabGroup, plan: TabGroup.MovePlan)] = []
    for group in allGroups {
      guard let plan = group.plan(move) else { return false }
      plans.append((group, plan))
    }
    guard (try? RootFiles.move(move)) != nil else { return false }
    for (group, plan) in plans { group.apply(plan, of: move) }
    return true
  }

  func moveToTrash(_ url: URL) {
    let path = PathMove.itemPath(url.path)
    let opened = allGroups.reduce(into: [ObjectIdentifier: URL]()) {
      $0.merge($1.openedDocuments(in: path)) { first, _ in first }
    }
    Trash.move(URL(fileURLWithPath: path)) { [weak self] moved in
      guard moved else { return SystemBeep.ring() }
      for group in self?.allGroups ?? [] { group.didMoveToTrash(url, opened: opened) }
    }
  }
}
