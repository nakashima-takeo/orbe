import Foundation

enum StartPlace: Equatable, Sendable {
  case folder
  case newBranch(WorktreeSource.ID)
  case source(WorktreeSource)
  case sent(WorktreeSource.ID, number: Int?, name: String?)

  var source: WorktreeSource.ID? {
    switch self {
    case .folder: nil
    case .newBranch(let id): id
    case .source(let source): source.id
    case .sent(let id, _, _): id
    }
  }

  fileprivate var prompt: String? {
    if case .source(let source) = self { source.prompt } else { nil }
  }
}

extension WorktreeSources {
  func place(for source: WorktreeSource.ID) -> StartPlace? {
    if source == newBranch { return .newBranch(source) }
    return groups.values.lazy.flatMap(\.items).first { $0.id == source }.map(StartPlace.source)
  }
}

struct Opening: Equatable {
  enum Target: Hashable, Sendable {
    case new(in: WorkspaceRef)
    case retry(StartRef, in: WorkspaceRef)

    var workspace: WorkspaceRef {
      switch self {
      case .new(let workspace), .retry(_, let workspace): workspace
      }
    }

    var start: StartRef? { if case .retry(let start, _) = self { start } else { nil } }

    func isGone(from macs: [Mac]) -> Bool {
      switch self {
      case .new(let workspace): macs.hasRemoved(workspace)
      case .retry(let start, _): macs.hasEnded(start)
      }
    }
  }

  enum Worktree: Equatable {
    case unavailable
    case choice(Loading<StartPlace>)

    var place: StartPlace? {
      switch self {
      case .unavailable: .folder
      case .choice(.loaded(let place)): place
      case .choice(.loading), .choice(.failed): nil
      }
    }
  }

  private var draft = InstructionDraft()
  var agent: StartOption.ID? {
    didSet { if agent != oldValue { draft.endAttempt() } }
  }
  var place: StartPlace? {
    didSet { if place.map(\.source) != oldValue.map(\.source) { draft.endAttempt() } }
  }

  init(text: String = "", agent: StartOption.ID? = nil, place: StartPlace? = nil) {
    draft.text = text
    self.agent = agent
    self.place = place
  }

  var text: String {
    get { draft.text }
    set { draft.text = newValue }
  }

  var instruction: String { draft.instruction }

  mutating func attempt() -> UUID { draft.attempt() }

  mutating func endAttempt() { draft.endAttempt() }

  mutating func choose(_ place: StartPlace) {
    if instruction.isEmpty || text == self.place?.prompt { text = place.prompt ?? "" }
    self.place = place
  }

  func worktree(from sources: Loading<WorktreeSources>) -> Worktree {
    if case .loaded(let sources) = sources, sources.isEmpty, place?.source == nil {
      return .unavailable
    }
    if let place { return .choice(.loaded(place)) }
    return switch sources {
    case .loading: .choice(.loading)
    case .loaded(let sources):
      .choice(.loaded(sources.newBranch.map(StartPlace.newBranch) ?? .folder))
    case .failed: .choice(.failed)
    }
  }
}

extension AppState {
  func worktree(for target: Opening.Target) -> Opening.Worktree {
    guard macs.all[target.workspace.mac]?.offersWorktrees == true else { return .unavailable }
    if isReading(target) { return .choice(.loading) }
    return self[opening: target].worktree(from: macs.worktreeSources(in: target.workspace))
  }

  func sourceList(in workspace: WorkspaceRef) -> WorktreeSourceList {
    let latest = macs.latestWorktreeSources(in: workspace)
    let isOffline = macs.all[workspace.mac]?.outage != nil
    return WorktreeSourceList(
      local: macs.worktreeSources(in: workspace),
      latest: latest == .loading && isOffline ? .failed : latest)
  }

  func choose(_ place: StartPlace, for target: Opening.Target) {
    guard path.last == .worktreeSources(target) else { return }
    self[opening: target].choose(place)
    path.removeLast()
  }
}
