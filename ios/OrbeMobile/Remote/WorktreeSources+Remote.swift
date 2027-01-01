import OrbeRemoteWire

extension WorktreeSources {
  init(_ sources: StartSources) {
    self.init(
      newBranch: sources.newBranch?.id,
      groups: [
        .branch: Group(sources.branches) {
          WorktreeSource(id: $0.id, kind: .branch, title: $0.title, hasWorktree: $0.hasWorktree)
        },
        .issue: Group(sources.issues) { WorktreeSource($0, kind: .issue) },
        .pullRequest: Group(sources.pullRequests) { WorktreeSource($0, kind: .pullRequest) },
      ])
  }
}

extension WorktreeSources.Group {
  fileprivate init<Candidate>(
    _ candidates: StartSources.Candidates<Candidate>, _ source: (Candidate) -> WorktreeSource
  ) {
    self.init(items: candidates.items.map(source), message: candidates.message)
  }
}

extension WorktreeSource {
  fileprivate init(_ item: StartSources.Item, kind: Kind) {
    self.init(
      id: item.id, kind: kind, number: item.number, title: item.title,
      hasWorktree: item.hasWorktree, prompt: item.prompt)
  }
}
