import Foundation

@MainActor
final class EditorDiffPullRequest: EditorDiffSource {
  let id: EditorDiff.Key
  let state: PullRequestState
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private var read: (ends: PullRequestState.DiffEnds, resolution: EditorDiff.Resolution)?
  private var reading: PullRequestState.DiffEnds?
  private var sawReading = false

  init(id: EditorDiff.Key, state: PullRequestState) {
    self.id = id
    self.state = state
    state.addObserver(self)
  }

  deinit {
    let state = self.state
    MainActor.assumeIsolated { state.removeObserver(self) }
  }

  func beginWatching() {
    state.beginWatching()
  }

  func endWatching() {
    state.endWatching()
  }

  func resolve() -> EditorDiff.Resolution {
    switch state.bounds {
    case .none, .fetching: return .wait
    case .failed(_, .commitsMissing): return .unavailable(.pullRequestCommitsMissing)
    case .failed(_, .unrelated): return .unavailable(.pullRequestUnrelated)
    case .failed(_, .unreadable): return .unavailable(.failed)
    case .ready(_, let ends):
      if let read, read.ends == ends { return read.resolution }
      load(ends)
      return .wait
    }
  }

  var isCaughtUp: Bool {
    guard case .ready(_, let ends) = state.bounds else { return false }
    return read?.ends == ends
  }

  func ends(of texts: EditorDiff.SideTexts) -> PullRequestState.DiffEnds? {
    guard let read, case .revisions(let sides, _) = read.resolution, sides == texts else {
      return nil
    }
    return read.ends
  }

  private func load(_ ends: PullRequestState.DiffEnds) {
    guard reading != ends, let repo = state.repo else { return }
    reading = ends
    let path = id.path
    repo.version(of: ends.renames[path] ?? path, atCommit: ends.mergeBase) { [weak self] old in
      repo.version(of: path, atCommit: ends.head) { [weak self] new in
        guard let self, reading == ends else { return }
        reading = nil
        read = (ends, EditorDiff.resolution(old: old, new: new))
        onChange?(.material)
      }
    }
  }
}

extension EditorDiffPullRequest: PullRequestStateObserver {
  func pullRequestStateDidChange(_ state: PullRequestState) {
    if state.isReading, !sawReading, let read, case .unavailable(.failed) = read.resolution,
      case .ready(_, let ends) = state.bounds, read.ends == ends
    {
      load(ends)
    }
    sawReading = state.isReading
    onChange?(.material)
  }
}
