import AppKit

extension WindowController {
  private var allFaces: [GroupFaces] {
    workspaces.flatMap(store.groups(in:)).map(faces(of:))
  }

  func rename(_ move: PathMove) -> Bool {
    var plans: [(faces: GroupFaces, plan: GroupFaces.MovePlan)] = []
    for faces in allFaces {
      guard let plan = faces.plan(move) else { return false }
      plans.append((faces, plan))
    }
    guard (try? RootFiles.move(move)) != nil else { return false }
    for (faces, plan) in plans { faces.apply(plan, of: move) }
    return true
  }

  func moveToTrash(_ url: URL) {
    let path = PathMove.itemPath(url.path)
    let opened = allFaces.reduce(into: [ObjectIdentifier: URL]()) {
      $0.merge($1.openedDocuments(in: path)) { first, _ in first }
    }
    Trash.move(URL(fileURLWithPath: path)) { [weak self] moved in
      guard moved else { return SystemBeep.ring() }
      for faces in self?.allFaces ?? [] { faces.didMoveToTrash(url, opened: opened) }
    }
  }
}
