import Foundation
import OrbeEditorCore

extension EditorSession {
  struct MovePlan {
    fileprivate let moved: [(document: EditorDocument, path: String)]
    fileprivate let displaced: [EditorDocument]
  }

  func plan(_ move: PathMove) -> MovePlan? {
    var moved: [(document: EditorDocument, path: String)] = []
    var destinations: [String] = []
    var staying: [(document: EditorDocument, path: String)] = []
    let listed = Set(documents.map(ObjectIdentifier.init))
    for document in heldDocuments {
      let path = GitWorktreeRoot.normalizedPath(evenIfMissing: document.url.path)
      let isListed = listed.contains(ObjectIdentifier(document))
      if let destination = move.destination(of: path) {
        moved.append((document, destination))
        if isListed { destinations.append(destination) }
      } else if isListed {
        staying.append((document, path))
      }
    }
    let displaced = staying.filter { other in
      destinations.contains { move.isSamePlace($0, other.path) }
    }.map { $0.document }
    guard !displaced.contains(where: \.isDirty) else { return nil }
    return MovePlan(moved: moved, displaced: displaced)
  }

  func apply(_ plan: MovePlan) {
    remove(plan.displaced)
    for (document, path) in plan.moved {
      relocate(document, to: URL(fileURLWithPath: path).resolvingSymlinksInPath())
    }
  }

  @discardableResult
  func locate(_ url: URL) -> URL {
    let url = url.resolvingSymlinksInPath()
    let path = url.path
    let misspelled = heldDocuments.filter {
      $0.url != url && $0.url.path.caseInsensitiveCompare(path) == .orderedSame
        && $0.url.resolvingSymlinksInPath() == url
    }
    guard !misspelled.isEmpty else { return url }
    for document in misspelled { relocate(document, to: url) }
    DispatchQueue.main.async { [weak self] in self?.onChange?() }
    return url
  }

  func settleDiffs(_ plan: MovePlan) {
    for (document, _) in plan.moved {
      remakeDiffs(using: document) { $0.id.url.resolvingSymlinksInPath() != document.url }
    }
    for document in plan.displaced {
      remakeDiffs(using: document)
      release(document)
    }
  }
}
