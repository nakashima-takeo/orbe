import Foundation

extension PullRequestState {
  func isViewed(_ path: String) -> Bool { viewedSnapshot.contains(path) }

  var viewedSnapshot: ViewedSnapshot {
    ViewedSnapshot(viewed: viewed, pending: pendingViewed)
  }

  struct ViewedSnapshot {
    let viewed: [String: Bool]
    let pending: [String: PendingViewed]

    func contains(_ path: String) -> Bool { pending[path]?.value ?? viewed[path] ?? false }
  }

  var viewedCount: (viewed: Int, total: Int) {
    let files = content?.files ?? []
    return (files.filter { isViewed($0.path) }.count, files.count)
  }

  func dismissViewedFailure() {
    viewedFailure = nil
  }

  func setViewed(_ value: Bool, paths: [String]) {
    guard let content else { return }
    let known = Set(content.files.map(\.path))
    let targets = Set(paths.filter { known.contains($0) && isViewed($0) != value })
    guard !targets.isEmpty else { return }
    viewedFailure = nil
    let order = issueOrder()
    for path in targets { pendingViewed[path] = PendingViewed(value: value, order: order) }
    writes.append(ViewedWrite(value: value, paths: targets, nodeID: content.nodeID, order: order))
    sendNextWrite()
    notify()
  }

  private func sendNextWrite() {
    guard !isWriting, let next = writes.first else { return }
    isWriting = true
    source.setViewed(next.value, next.paths, next.nodeID) { [weak self] result in
      guard let self else { return }
      writes.removeFirst()
      isWriting = false
      let accepted = issueOrder()
      for path in next.paths {
        if result.written.contains(path) {
          viewed[path] = next.value
          viewedOrder[path] = accepted
        }
        if pendingViewed[path]?.order == next.order { pendingViewed[path] = nil }
      }
      if let reason = result.failure { viewedFailure = reason }
      notify()
      sendNextWrite()
      if result.failure == .timedOut { reload() }
    }
  }
}
