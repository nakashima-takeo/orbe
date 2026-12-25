import Foundation

struct SyntaxReception {
  private let registry: LanguageRegistry
  private let inbox: AnalysisInbox
  private let quietDelay: DispatchTimeInterval
  private(set) var worker: SyntaxWorker?
  private var generation = 0
  private var progress: SyntaxProgress
  private var visibleRequest = 0
  private(set) var hasBeenShown = false

  init(
    text: TextRope, version: Int, language: SyntaxLanguage?, registry: LanguageRegistry,
    inbox: AnalysisInbox, quietDelay: DispatchTimeInterval
  ) {
    self.registry = registry
    self.inbox = inbox
    self.quietDelay = quietDelay
    progress = .initial(version: version)
    start(text: text, version: version, language: language)
  }

  private mutating func start(text: TextRope, version: Int, language: SyntaxLanguage?) {
    worker = language.flatMap { registry.rules(for: $0) }.map {
      SyntaxWorker(
        text: text, version: version, generation: generation, rules: $0, registry: registry,
        inbox: inbox, quietDelay: quietDelay)
    }
  }

  mutating func restart(
    text: TextRope, version: Int, language: SyntaxLanguage?, roles: inout RoleRuns
  ) -> ReleasedParts {
    let released = ReleasedParts(
      text: TextRope(), synced: TextRope(), roles: roles, syntax: release())
    roles = RoleRuns(length: text.length)
    generation += 1
    progress = .initial(version: version)
    start(text: text, version: version, language: language)
    return released
  }

  var receivedVersion: Int? { worker == nil ? nil : progress.version }

  func isFirstColorReady(at version: Int) -> Bool {
    guard worker != nil else { return true }
    guard progress.version == version else { return false }
    return progress.complete || (progress.visibleReady && progress.visibleRequest == visibleRequest)
  }

  func isComplete(at version: Int) -> Bool {
    worker == nil || (progress.version == version && progress.complete)
  }

  mutating func receive(
    _ outcomes: [SyntaxOutcome], roles: inout RoleRuns,
    edits: (Int) -> ArraySlice<VersionedEdit>?
  ) -> IndexSet {
    let outcomes = outcomes.filter { $0.generation == generation }
    var changedRoles = IndexSet()
    for outcome in outcomes {
      guard let applied = edits(outcome.version) else { continue }
      changedRoles.formUnion(
        EditSweep.batches(applied: applied.map(\.edit)).reduce(outcome.changed) { $1.track($0) })
    }
    if let outcome = outcomes.last, let applied = edits(outcome.version) {
      var latest = outcome.roles
      for record in applied { latest.apply(record.edit) }
      roles = latest
      progress = SyntaxProgress(
        version: outcome.version, visibleRequest: outcome.visibleRequest,
        visibleReady: outcome.visibleReady, complete: outcome.complete)
    }
    return changedRoles
  }

  mutating func setVisible(_ lines: [ClosedRange<Int>]) {
    visibleRequest += 1
    worker?.setVisible(lines, request: visibleRequest)
  }

  mutating func beginShowing(ready: Bool) -> Bool {
    guard !hasBeenShown else { return false }
    hasBeenShown = true
    guard let worker, !ready else { return false }
    worker.boost()
    return true
  }

  mutating func release() -> SyntaxWorker? {
    defer { worker = nil }
    worker?.cancel()
    return worker
  }

  static func hurrying(_ worker: SyntaxWorker?, _ body: () -> Bool) -> Bool {
    worker?.setHurry(true)
    defer { worker?.setHurry(false) }
    worker?.boost()
    return body()
  }

  static func wait(
    on inbox: AnalysisInbox, until deadline: DispatchTime, receive: () -> Void,
    _ done: () -> Bool
  ) -> Bool {
    receive()
    while !done() {
      guard inbox.wait(until: deadline) else { break }
      receive()
    }
    return done()
  }
}
