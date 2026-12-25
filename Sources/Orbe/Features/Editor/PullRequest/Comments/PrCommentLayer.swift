import AppKit
import OrbeEditorCore

@MainActor
final class PrCommentLayer {
  let pullRequest: EditorDiffPullRequest
  private let current: BranchPullRequest
  var onRowsChange: (_ then: (() -> Void)?) -> Void = { _ in }
  var onConfirm: (EditorConfirmContent, @escaping () -> Void) -> Void = { _, _ in }
  var onCommentMenu: ((PrCommentMenuTarget) -> NSMenu?)?
  let language: () -> Language
  var threads: [String: PrCommentZone] = [:]
  var lastPlaced: [String: PullRequestState.CommentSpot] = [:]
  var held: [String: PrCommentPlacement] = [:]
  var drafts: [PrCommentPlacement] = []
  var revealRequest: RevealRequest?
  var onRevealChange: () -> Void = {}
  var onRevealFail: (ScrollMotion) -> Void = { _ in }
  var highlighted: String?
  var highlightTimer: Timer?
  private(set) var shownThreads: [String: DiffRows.Zone] = [:]
  private var commentable: (ends: PullRequestState.DiffEnds, hunks: GitDiffHunkLines?)?
  private(set) var placed: Placed?
  var placing: Placing?
  weak var oldSurface: (any TextSurface)?
  weak var stack: (any SurfaceStack)?
  var writes = PrCommentWrites() {
    didSet { followWrites() }
  }
  private var clock: Timer?

  typealias Field = (zone: PrCommentZone, composer: PrCommentComposer)

  struct Placing {
    var zones: [PrCommentZone]
    var moved: [Field]
    var lost: [Field]
    weak var keyed: PrCommentComposer?
    var failedReveal: ScrollMotion?
  }

  struct Placed {
    let ends: PullRequestState.DiffEnds
    let shown: EditorDiff.SideTexts
    let lines: LineCorrespondence
  }

  init(pullRequest: EditorDiffPullRequest, language: @escaping () -> Language) {
    self.pullRequest = pullRequest
    self.language = language
    current = BranchPullRequest.shared(
      for: pullRequest.id.root, source: pullRequest.state.source)
    let clock = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(clock, forMode: .common)
    self.clock = clock
    pullRequest.state.addCommentDraftsObserver(self)
    followWrites()
  }

  deinit {
    let state = pullRequest.state
    clock?.invalidate()
    highlightTimer?.invalidate()
    MainActor.assumeIsolated { state.removeCommentDraftsObserver(self) }
  }

  private func tick() {
    for zone in threads.values { zone.redraw() }
  }

  var isCurrentPullRequest: Bool { current.state === state && state.isOpenPullRequest }

  var state: PullRequestState { pullRequest.state }
  var path: String { pullRequest.id.path }

  var isSettled: Bool {
    !threads.values.contains(where: \.isTypesetting) && drafts.allSatisfy(\.isSettled)
      && held.values.allSatisfy(\.isSettled) && (placed == nil || commentable?.hunks != nil)
  }

  func zone(thread id: String) -> PrCommentZone? { threads[id] }

  func draft(at range: DiffLineRange) -> PrCommentZone? {
    drafts.first { $0.range == range }?.zone
  }

  func notes(shown: EditorDiff.SideTexts?, lines: LineCorrespondence) -> DiffRows.Notes {
    let (notes, failedReveal) = compose(shown: shown, lines: lines)
    placing = Placing(
      zones: notes.zones.compactMap { $0.zone as? PrCommentZone }, moved: placing?.moved ?? [],
      lost: placing?.lost ?? [], keyed: placing.map(\.keyed) ?? keyedComposer,
      failedReveal: failedReveal ?? placing?.failedReveal)
    shownThreads = Dictionary(
      notes.zones.compactMap { placed in
        (placed.zone as? PrCommentZone)?.threadID.map { ($0, placed) }
      }, uniquingKeysWith: { first, _ in first })
    return notes
  }

  private func compose(shown: EditorDiff.SideTexts?, lines: LineCorrespondence) -> (
    notes: DiffRows.Notes, failedReveal: ScrollMotion?
  ) {
    guard let shown,
      let ends = pullRequest.ends(of: shown) ?? (placed?.shown == shown ? placed?.ends : nil)
    else {
      placed = nil
      return (DiffRows.Notes(), nil)
    }
    let current = Placed(ends: ends, shown: shown, lines: lines)
    placed = current
    let language = language()
    var notes = DiffRows.Notes()
    let markable = commentableHunks(ends)
    notes.commentable = markable ?? DiffRows.CommentHunks()
    adoptDrafts()
    let pendingReview = state.knownPendingReview
    for (id, zone) in threads {
      zone.setEdits(state.commentDrafts.threads[id]?.edits ?? [:])
      zone.pendingReview = pendingReview
    }
    let failedReveal = settleRevealRequest(ends: ends, deferringFail: true)
    if let read = state.threads(at: ends.head) {
      let ids = Set(read.map(\.id))
      for (id, zone) in threads where !ids.contains(id) { forget(id, zone) }
      let ordered = read.filter { $0.path == path }.sorted { a, b in
        (a.comments.first?.createdAt ?? .distantPast, a.id)
          < (b.comments.first?.createdAt ?? .distantPast, b.id)
      }
      for thread in ordered {
        guard state.placement(of: thread, shown: ends) == .placeable, let lines = thread.lines
        else {
          hold(thread)
          continue
        }
        let zone = zone(for: thread, lines: lines)
        held[thread.id] = nil
        zone.notice = nil
        zone.isLineMoving = false
        zone.language = language
        zone.isWriting = state.isWritingReview(.thread(thread.id))
        let spot = PullRequestState.CommentSpot(
          range: Self.shownRange(lines, notes.commentable), ends: ends, basis: shown)
        lastPlaced[thread.id] = spot
        place(zone, at: spot, in: &notes)
      }
    } else {
      keepPlaced(current, language: language, in: &notes)
    }
    placeFollowing(current, commentable: markable, language: language, in: &notes)
    return (notes, failedReveal)
  }

  private func placeFollowing(
    _ current: Placed, commentable: DiffRows.CommentHunks?, language: Language,
    in notes: inout DiffRows.Notes
  ) {
    let following =
      held.sorted { a, b in
        let (x, y) = (a.value.zone.firstCommentTime, b.value.zone.firstCommentTime)
        return (x, a.key) < (y, b.key)
      }.map(\.value) + drafts
    let ends = current.ends
    let shown = current.shown
    for placement in following {
      placement.follow(ends, shown: shown, commentable: commentable) { [weak self] in
        self?.onRowsChange(nil)
      }
      if let serial = placement.zone.draftSerial {
        placement.zone.notice = placement.isGone ? .lineGone : nil
        placement.zone.isWriting = state.isWritingReview(.comment(serial))
        if !placement.isGone { notes.overrides.append(.init(range: placement.range, kind: .draft)) }
      }
      placement.zone.language = language
      notes.zones.append(
        DiffRows.Zone(
          version: placement.version, line: placement.range.end.line, zone: placement.zone))
    }
  }

  private func keepPlaced(
    _ current: Placed, language: Language, in notes: inout DiffRows.Notes
  ) {
    let ordered = threads.sorted { a, b in
      (a.value.firstCommentTime, a.key) < (b.value.firstCommentTime, b.key)
    }
    for (id, zone) in ordered where held[id] == nil {
      guard let spot = lastPlaced[id], spot.basis == current.shown,
        case .thread(let thread) = zone.subject,
        state.keepsPlacement(of: thread, shown: current.ends)
      else {
        _ = startHolding(id, zone)
        continue
      }
      zone.language = language
      zone.isWriting = state.isWritingReview(.thread(id))
      place(zone, at: spot, in: &notes)
    }
  }

  private func place(
    _ zone: PrCommentZone, at spot: PullRequestState.CommentSpot, in notes: inout DiffRows.Notes
  ) {
    let end = spot.range.end
    notes.zones.append(DiffRows.Zone(version: end.version, line: end.line, zone: zone))
    notes.overrides.append(.init(range: spot.range, kind: .thread))
  }

  private static func shownRange(_ lines: GitHubLineRange, _ commentable: DiffRows.CommentHunks)
    -> DiffLineRange
  {
    let range = DiffLineRange(lines)
    guard let start = range.start, commentable.index(of: start.line, start.version) == nil else {
      return range
    }
    return DiffLineRange(start: nil, end: range.end)
  }

  private func hold(_ thread: GitHubPullRequestReview.Thread) {
    guard let zone = threads[thread.id], startHolding(thread.id, zone) else { return }
    zone.notice = .detached
    zone.update(.thread(thread))
    zone.isWriting = state.isWritingReview(.thread(thread.id))
  }

  private func forget(_ id: String, _ zone: PrCommentZone) {
    guard startHolding(id, zone) else {
      threads[id] = nil
      lastPlaced[id] = nil
      held[id] = nil
      return
    }
    zone.notice = .deleted
  }

  private func startHolding(_ id: String, _ zone: PrCommentZone) -> Bool {
    if held[id] != nil { return true }
    guard let draft = state.commentDrafts.threads[id] else { return false }
    zone.isCollapsed = false
    held[id] = PrCommentPlacement(zone: zone, origin: draft.spot)
    return true
  }

  private func zone(for thread: GitHubPullRequestReview.Thread, lines: GitHubLineRange)
    -> PrCommentZone
  {
    if let zone = threads[thread.id] {
      zone.lines = lines
      zone.update(.thread(thread))
      return zone
    }
    return makeZone(thread, lines: lines)
  }

  func commentableHunks(_ ends: PullRequestState.DiffEnds) -> DiffRows.CommentHunks? {
    if commentable?.ends != ends {
      commentable = (ends, nil)
      let path = path
      state.repo?.hunkLines(
        from: ends.mergeBase, to: ends.head, path: path, originalPath: ends.renames[path]
      ) { [weak self] hunks in
        guard let self, commentable?.ends == ends else { return }
        commentable = (ends, hunks ?? GitDiffHunkLines(hunks: []))
        onRowsChange(nil)
      }
    }
    guard let found = commentable?.hunks else { return nil }
    let agrees = state.agreesOnRename(of: path, ends)
    let lines = { (range: Range<Int>) in (range.lowerBound - 1)..<(range.upperBound - 1) }
    return DiffRows.CommentHunks(
      items: found.hunks.map { hunk in
        DiffRows.CommentHunk(
          old: agrees ? lines(hunk.old) : lines(hunk.old).lowerBound..<lines(hunk.old).lowerBound,
          new: lines(hunk.new))
      })
  }
}

extension PrCommentLayer: SurfaceLeadingMarkTarget {
  func surface(
    _ surface: any TextSurface, didMarkFrom first: LeadingMarkLine, to last: LeadingMarkLine
  ) {
    let line = { (line: LeadingMarkLine) -> DiffLine in
      switch line {
      case .document(let line):
        DiffLine(
          version: self.oldSurface.map { $0 === surface } == true ? .old : .new, line: line)
      case .source(let line): DiffLine(version: .old, line: line)
      }
    }
    openDraft(DiffLineRange(start: line(first), end: line(last)))
  }
}
