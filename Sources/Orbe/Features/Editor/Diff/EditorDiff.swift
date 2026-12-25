import Foundation
import OrbeEditorCore

@MainActor
final class EditorDiff {
  let id: Key
  let source: any EditorDiffSource
  let surfaces: EditorSurfaces
  private(set) var old: RevisionDocument?
  private(set) var middle: RevisionDocument?
  private(set) var newRevision: RevisionDocument?
  var newRevisionSurface: (any TextSurface)?
  private var hiddenTop: RowPosition?
  var oldSurface: (any TextSurface)?
  private(set) var resolved: ResolvedState = .none
  private(set) var layeredIndexSide: DiffStage.SideText = .absent
  var applied: Applied?
  private(set) var content: Content = .loading
  var onFocusChange: ((Bool) -> Void)?
  private(set) var presented: Mode?
  var onPresentationChange: (() -> Void)?
  var onPlanChange: (() -> Void)?
  var currentLineSelection: () -> DiffLineSelection? = { nil }
  var onNumberSelect: ((NumberSelectEvent, any TextSurface) -> Void)?
  var onStageAction: ((DiffStageAction) -> Void)?
  var gutterActions: [DiffStageAction] = []
  var isListed = false
  var holdsTop: () -> Bool = { true }
  private(set) var oldSource: String??
  var middleSource: String?
  private(set) var newSource: String??
  private(set) var oldSide = DiffRows.Side(nil)
  private(set) var newRevisionSide = DiffRows.Side(nil)
  var revisionsComputing: RevisionSpec?
  var stagedComputing: SideTexts?
  var layeredRevisionsComputing: LayeredRevisions?
  var stagedComparisonCache: (texts: SideTexts, comparison: LineComparison)?
  var pending = false
  var stale = true
  var placement = Placement.catchingUp
  private(set) var hasBeenShown = false
  var lineReveal: (line: DiffLine, motion: ScrollMotion)?
  var onRevealFail: ((ScrollMotion) -> Void)?
  var onRevealSurface: ((any TextSurface) -> Void)?
  var surfacesChanged = false
  var planChanged = false
  var carried: Carried?
  let comments: PrCommentLayer?
  var onConfirm: ((EditorConfirmContent, @escaping () -> Void) -> Void)?
  var folding = Folding()
  var onFoldsOpen: ((Folding) -> Void)?

  init(
    id: Key, source: any EditorDiffSource, surfaces: EditorSurfaces,
    comments: PrCommentLayer? = nil
  ) {
    self.id = id
    self.source = source
    self.surfaces = surfaces
    self.comments = comments
    source.onChange = { [weak self] change in
      switch change {
      case .material: self?.sourcesDidChange()
      case .document(let previous): self?.documentDidSwitch(from: previous)
      }
    }
    comments?.onRowsChange = { [weak self] in self?.applyRows(then: $0) }
    comments?.onRevealChange = { [weak self] in self?.revealRequested() }
    comments?.onRevealFail = { [weak self] motion in self?.onRevealFail?(motion) }
    comments?.onConfirm = { [weak self] content, action in self?.onConfirm?(content, action) }
  }

  convenience init(id: Key, documents: Documents, surfaces: EditorSurfaces) throws {
    switch id.kind {
    case .workingTree:
      try self.init(
        id: id, source: EditorDiffWorkingTree(id: id, documents: documents), surfaces: surfaces)
    case .staged: self.init(id: id, source: EditorDiffStaged(id: id), surfaces: surfaces)
    case .allChanges:
      try self.init(
        id: id, source: EditorDiffAllChanges(id: id, documents: documents), surfaces: surfaces)
    case .pullRequest(let state):
      let source = EditorDiffPullRequest(id: id, state: state)
      self.init(
        id: id, source: source, surfaces: surfaces,
        comments: PrCommentLayer(pullRequest: source, language: surfaces.language))
    case .commit(let commit):
      self.init(id: id, source: EditorDiffCommit(id: id, commit: commit), surfaces: surfaces)
    }
  }

  var document: EditorDocument? { source.document }

  var newSurface: (any TextSurface)? { content == .ready ? newSideSurface : nil }

  var newSideSurface: (any TextSurface)? { document?.surface ?? newRevisionSurface }

  var isSubmodule: Bool { resolved.isSubmodule }

  var revisionHunks: [LineHunk] {
    if case .revisions(_, let comparison, _, _) = resolved { return comparison.hunks }
    return []
  }

  var shownRevisionTexts: SideTexts? {
    if case .revisions(let texts, _, _, _) = resolved { return texts }
    return nil
  }

  func documentDidSwitch(from previous: EditorDocument?) {
    dropOldSurface()
    surfacesChanged = true
    setResolved(.none)
    if presented != nil, let previous { release(previous) }
    clearApplied()
    settleContent()
    guard presented != nil, let document else { return }
    follow(document)
  }

  func setResolved(_ next: ResolvedState, indexSide: DiffStage.SideText? = nil) {
    let previousIndex = resolved.layeredIndex
    resolved = next
    if applied != nil, !utf8Equal(previousIndex, next.layeredIndex) {
      planChanged = true
    }
    if let index = next.layeredIndex {
      if !utf8Equal(previousIndex, index) {
        layeredIndexSide = indexSide ?? DiffStage.SideText(index)
      }
      if !utf8Equal(middleSource, index) { dropMiddle() }
    } else {
      layeredIndexSide = .absent
      dropMiddle()
      stagedComparisonCache = nil
    }
  }

  func present(_ mode: Mode) {
    surfaces.transact {
      let switching = presented != nil && presented != mode
      if switching { dropOldSurface() }
      presented = mode
      if let document { follow(document) }
      if stale { refresh() } else { applyRows() }
    }
  }

  private func follow(_ document: EditorDocument) {
    document.onHunksChange = { [weak self] in self?.hunksDidChange($0) }
    document.onEdit = { [weak self] in self?.documentTextDidChange() }
    document.onViewportChange = { [weak self] in self?.viewportDidChange() }
    document.comparisonPurpose = .diff
  }

  func prepareToShow(until deadline: DispatchTime) {
    guard content == .ready, placement == .placed, !hasBeenShown else { return }
    hasBeenShown = true
    viewportDidChange()
    old?.prepareToShow(until: deadline)
    middle?.prepareToShow(until: deadline)
    newRevision?.prepareToShow(until: deadline)
    document?.prepareToShow(until: deadline)
  }

  func dismiss() {
    guard presented != nil else { return }
    presented = nil
    stale = true
    planChanged = false
    revisionsComputing = nil
    stagedComputing = nil
    layeredRevisionsComputing = nil
    dropOldSurface()
    if let document {
      release(document)
      applied = nil
    }
  }

  private func release(_ document: EditorDocument) {
    document.onHunksChange = nil
    document.onEdit = nil
    document.onViewportChange = nil
    document.comparisonPurpose = .marks
  }

  func dropOldSurface() {
    oldSurface?.close()
    old?.detach()
    guard oldSurface != nil else { return }
    oldSurface = nil
    surfacesChanged = true
  }

  func clearApplied() {
    if applied != nil { planChanged = true }
    applied = nil
    gutterActions = []
  }

  func settleContent() {
    let next: Content =
      if case .unavailable(let reason) = resolved {
        .unavailable(reason)
      } else if let applied, applied.mode == presented {
        .ready
      } else {
        .loading
      }
    guard next != content else { return }
    content = next
    if next != .ready { dropOldSurface() }
    surfacesChanged = true
  }

  func settleSurfaces() {
    guard surfacesChanged else { return }
    surfacesChanged = false
    onPresentationChange?()
  }

  func settlePlanChange() {
    guard planChanged, presented != nil else { return }
    planChanged = false
    onPlanChange?()
  }

  func setOld(_ text: String?) {
    guard !utf8Equal(oldSource, .some(text)) else { return }
    oldSource = .some(text)
    applied = nil
    dropOldSurface()
    let revision = RevisionDocument(text: text ?? "", name: id.url, registry: surfaces.registry)
    revision.onRolesChange = { [weak self] ranges in
      guard let self else { return }
      newSideSurface?.rowSourceRolesDidChange(ranges)
    }
    revision.onViewportChange = { [weak self] in self?.viewportDidChange() }
    revision.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }
    revision.onUserInput = { [weak self] in self?.userDidInput() }
    old = revision
    oldSide = DiffRows.Side(text == nil ? nil : revision.text)
  }

  func ensureMiddle() -> RevisionDocument? {
    guard let indexText = resolved.layeredIndex else { return nil }
    if let middle, utf8Equal(middleSource, indexText) { return middle }
    let revision = RevisionDocument(text: indexText, name: id.url, registry: surfaces.registry)
    revision.onRolesChange = { [weak self] ranges in
      guard let self else { return }
      oldSurface?.rowSourceRolesDidChange(ranges)
      newSideSurface?.rowSourceRolesDidChange(ranges)
    }
    middle = revision
    middleSource = indexText
    return revision
  }

  func dropMiddle() {
    middle = nil
    middleSource = nil
  }

  func surfacesWillMove(keeping mounted: [any TextSurface]) {
    guard let surface = newRevisionSurface else { return }
    if mounted.contains(where: { $0 === surface }) {
      hiddenTop = nil
    } else if hiddenTop == nil {
      hiddenTop = surface.viewport.top
    }
  }

  func setNewRevision(_ text: String?, keepsOld: Bool) {
    guard !utf8Equal(newSource, .some(text)) else { return }
    newSource = .some(text)
    if let previous = newRevisionSurface {
      let top = hiddenTop ?? previous.viewport.top
      if placement == .placed {
        carried = keepsOld ? carriedAnchor(at: top, on: previous) : .position(top)
      }
      dropOldSurface()
      surfacesChanged = true
    }
    applied = nil
    let revision = RevisionDocument(text: text ?? "", name: id.url, registry: surfaces.registry)
    newRevision?.detach()
    revision.onViewportChange = { [weak self] in self?.viewportDidChange() }
    revision.onFocusChange = { [weak self] focused in self?.onFocusChange?(focused) }
    revision.onUserInput = { [weak self] in self?.userDidInput() }
    newRevision = revision
    newRevisionSide = DiffRows.Side(text == nil ? nil : revision.text)
    newRevisionSurface = surfaces.make()
    hiddenTop = nil
    if let surface = newRevisionSurface { revision.attach(surface) }
  }

  private func carriedAnchor(at top: RowPosition, on surface: any TextSurface) -> Carried {
    guard let applied else { return .position(top) }
    let row = surface.lineRow(of: top)
    switch applied.plan {
    case .twoWay(let lines, _):
      return .anchor(DiffRows.anchor(at: row, lines, side: applied.mode == .side))
    case .layered(let layers, _):
      return .anchor(
        DiffRows.layeredAnchor(at: row, layers, side: applied.mode == .side))
    }
  }
}
