import Foundation

extension ScmPanel {

  func readGraphAndHead(remoteRefsMayHaveMoved: Bool) {
    guard isShown else { return }
    guard liveFiles?.repo != nil else {
      headPush = nil
      return
    }
    readGraph()
    readUnpushed()
    readHead(remoteRefsMayHaveMoved: remoteRefsMayHaveMoved)
    if remoteRefsMayHaveMoved { readRemotes() }
  }

  private func readGraph() {
    guard isShown, let repo = liveFiles?.repo else {
      isReadingGraph = false
      return
    }
    if graphJob.isRunning {
      graphJob.again = true
      return
    }
    graphJob.isRunning = true
    isReadingGraph = true
    repo.commitGraph(limit: graphLimit) { [weak self] graph in
      guard let self else { return }
      graphJob.isRunning = false
      let again = graphJob.again
      graphJob.again = false
      isReadingGraph = again
      if let graph, graph != self.graph {
        self.graph = graph
        updateGraphRows()
      }
      onGraphDidRead()
      if again { readGraph() }
    }
  }

  private func readUnpushed() {
    guard isShown, let repo = liveFiles?.repo else { return }
    if unpushedJob.isRunning {
      unpushedJob.again = true
      return
    }
    unpushedJob.isRunning = true
    repo.unpushedCommits(limit: unpushedLimit) { [weak self] read in
      guard let self else { return }
      unpushedJob.isRunning = false
      if let read, read != unpushed { unpushed = read }
      if unpushedJob.again {
        unpushedJob.again = false
        readUnpushed()
      }
    }
  }

  private func readHead(remoteRefsMayHaveMoved: Bool) {
    guard isShown, let repo = liveFiles?.repo else { return }
    if remoteRefsMayHaveMoved { headPushIsStale = true }
    if headJob.isRunning {
      headJob.again = true
      return
    }
    headJob.isRunning = true
    repo.headPush { [weak self] read in
      guard let self else { return }
      headJob.isRunning = false
      let moved = read?.commit != headPush?.commit
      headPush = read
      if headJob.again {
        headJob.again = false
        readHead(remoteRefsMayHaveMoved: false)
      } else {
        headPushIsStale = false
      }
      if moved { onHeadDidMove() }
    }
  }

  private func readRemotes() {
    guard isShown, let repo = liveFiles?.repo else { return }
    if remotesJob.isRunning {
      remotesJob.again = true
      return
    }
    remotesJob.isRunning = true
    repo.remotes { [weak self] read in
      guard let self else { return }
      remotesJob.isRunning = false
      if let read { remotes = read }
      if remotesJob.again {
        remotesJob.again = false
        readRemotes()
      }
    }
  }

  var gitHubRemotes: [(name: String, repo: GitHubRepoName)] {
    remotes.compactMap { name, url in
      GitHubRepoName(remoteURL: url).map { (name: name, repo: $0) }
    }
    .sorted { a, b in
      (a.name == "origin") != (b.name == "origin") ? a.name == "origin" : a.name < b.name
    }
  }

  func gitHubRepository(of oid: String, completion: @escaping (GitHubRepoName?) -> Void) {
    let candidates = gitHubRemotes
    let knownRemotes = Array(remotes.keys)
    guard knownRemotes.count > 1 else { return completion(candidates.first?.repo) }
    guard let repo = liveFiles?.repo else { return completion(nil) }
    repo.remoteTrackingRefs(containing: oid) { [weak self] refs in
      let remotes = self.map { Array($0.remotes.keys) } ?? knownRemotes
      let currentCandidates = self?.gitHubRemotes ?? candidates
      let containingRemotes = Set(
        (refs ?? []).compactMap { ref -> String? in
          guard let short = GitRemoteBranchRef.droppingPrefix("refs/remotes/", from: ref) else {
            return nil
          }
          return GitRemoteBranchRef.matching(short, in: remotes)?.remote
        })
      let remote = currentCandidates.first { containingRemotes.contains($0.name) }
      completion(remote?.repo)
    }
  }

  private func updateGraphRows() {
    let summaries = (graph?.commits ?? []).map(CommitSummary.init)
    commitTree.setCommits(summaries, hasMore: graph?.hasMore ?? false)
  }

  func showMoreCommits() {
    graphLimit += Self.graphPage
    readGraph()
  }

  func refresh() {
    reopenIfFailed()
    liveFiles?.requestStatusRefresh()
    readGraphAndHead(remoteRefsMayHaveMoved: true)
    commitTree.reloadIncomplete()
  }

  func stagedDidChange() {
    guard let key = changes.stagedKey else {
      stagedLines = nil
      return
    }
    if key != stagedLines?.key { readStagedLines() }
  }

  private func readStagedLines() {
    guard isShown, !isReadingStagedLines, let repo = liveFiles?.repo,
      let key = changes.stagedKey
    else { return }
    isReadingStagedLines = true
    repo.stagedLineCounts { [weak self] counts in
      guard let self else { return }
      isReadingStagedLines = false
      if let counts { stagedLines = (key, counts) }
      if changes.stagedKey != key { stagedDidChange() }
    }
  }
}
