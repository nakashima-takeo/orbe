import AppKit
import OrbeEditorCore

@MainActor
final class EditorDiffList {
  enum Shape {
    case single
    case files
  }

  struct FileEntry {
    let key: EditorDiff.Key
    let id: AnyHashable
    let header: DiffHeaderZone
    var collapsed = false
    var mark: Bool?

    init(key: EditorDiff.Key, header: DiffHeaderZone) {
      self.key = key
      id = AnyHashable(key)
      self.header = header
    }
  }

  enum RevealTarget {
    case line(DiffLine)
    case thread(String, comment: String, highlight: Bool = false)
  }

  struct PendingReveal {
    let key: EditorDiff.Key
    let target: RevealTarget
    let motion: ScrollMotion
  }

  let shape: Shape
  private(set) var files: [EditorDiff.Key]
  let stack: any SurfaceStack
  let surfaces: EditorSurfaces
  let lead: (any EditorDiffLead)?
  let makeDiff: (EditorDiff.Key) throws -> EditorDiff
  let documentStack: (EditorDocument) -> DocumentStack
  private(set) var index: [EditorDiff.Key: Int]
  var entries: [FileEntry] = []
  var foldings: [EditorDiff.Key: EditorDiff.Folding] = [:]
  var commentWrites: [EditorDiff.Key: PrCommentWrites] = [:]
  var prepared: [EditorDiff.Key: EditorDiff] = [:]
  var notices: [EditorDiff.Key: DiffNoticeZone] = [:]
  private(set) var presented: EditorDiff.Mode?
  private(set) var layout: StackLayout
  var revealing: EditorDiff.Key?
  var pendingReveal: PendingReveal?
  var keySection: EditorDiff.Key?
  var keyIsLeft = false
  weak var keyComposer: PrCommentComposer?
  var watching = false
  var failed: Set<EditorDiff.Key> = []
  var preparingScheduled = false
  var firstShow: (deadline: DispatchTime, keys: Set<EditorDiff.Key>)?
  var batching = 0
  var needsCommit = false
  var unsettled: Set<EditorDiff.Key> = []
  var pendingDetach: [EditorDiff] = []
  var lenders: [ObjectIdentifier: DocumentStack] = [:]
  var handingOver: Set<ObjectIdentifier> = []
  var headerTracking = 0
  var derivedHeaders: Set<EditorDiff.Key> = []
  let usesActionGutter: Bool
  var lineSelection: DiffLineSelection?
  var selectionScroll: CGFloat?
  var progressCache: [EditorDiff.Key: DiffStageProgress] = [:]
  weak var guardedHeader: DiffHeaderZone?

  weak var surfaceHost: (any TextSurfaceHost)? {
    didSet { stack.host = surfaceHost }
  }
  var headerFacts: ((EditorDiff.Key, EditorDiff?, Shape) -> DiffHeaderFacts?)?
  var onChange: (() -> Void)?
  var onFocusChange: (() -> Void)?
  var onConfirm: ((EditorConfirmContent, @escaping () -> Void) -> Void)?
  var onHeaderPress: ((EditorDiff.Key, DiffHeaderControl) -> Void)?
  var onHeaderMenu: ((EditorDiff.Key) -> NSMenu?)?
  var onCommentMenu: ((PrCommentMenuTarget) -> NSMenu?)?
  var onStageAction: ((EditorDiff.Key, DiffStageAction) -> Void)?
  var onLineSelectionChange: ((LineSelectionChange) -> Void)?
  var onDividerDrag: ((CGFloat) -> Void)?
  var onDividerReset: (() -> Void)?
  var onRelease: ((EditorDiff) -> Void)?

  init(
    shape: Shape, lead: (any EditorDiffLead)? = nil, files: [EditorDiff.Key],
    usesActionGutter: Bool? = nil, surfaces: EditorSurfaces,
    documentStack: @escaping (EditorDocument) -> DocumentStack,
    makeDiff: @escaping (EditorDiff.Key) throws -> EditorDiff
  ) throws {
    precondition(shape == .files || files.count == 1, "個別の差分の並びは区画が 1 つ")
    guard let stack = surfaces.makeStack(.thumbs) else { throw EditorSurfaceError.noMetalDevice }
    let usesGutter = usesActionGutter ?? (files.first?.kind.usesStageGutter ?? false)
    self.shape = shape
    self.lead = shape == .files ? lead : nil
    self.files = files
    self.stack = stack
    self.surfaces = surfaces
    self.makeDiff = makeDiff
    self.documentStack = documentStack
    self.usesActionGutter = usesGutter
    index = Self.positions(of: files)
    layout = StackLayout(divider: Self.makeDivider(usesActionGutter: usesGutter))
    stack.delegate = self
    self.lead?.redraw = { [weak self] in self?.redrawLead() }
    entries.reserveCapacity(files.count)
    for key in files { entries.append(FileEntry(key: key, header: makeHeader(key))) }
    stack.setSections(sections(), layout: layout)
    if shape == .single, let key = files.first {
      attach(try makeDiff(key), key)
    }
    commitSections()
  }

  var single: EditorDiff? {
    shape == .single ? files.first.flatMap { prepared[$0] } : nil
  }

  func diff(of key: EditorDiff.Key) -> EditorDiff? { prepared[key] }

  func diff(using document: EditorDocument) -> EditorDiff? {
    prepared.values.first { $0.document === document }
  }

  var keyDiff: EditorDiff? { single ?? keySection.flatMap { prepared[$0] } }

  var editedDocument: EditorDocument? { keyDiff?.document }

  var documents: [EditorDocument] { prepared.values.compactMap(\.document) }

  func present(_ mode: EditorDiff.Mode, widths: DiffSideSplit.Widths) {
    perform {
      if presented != mode { keyComposer = nil }
      if mode == .inline { joinSelectedPairs() }
      presented = mode
      (layout.leftWidth, layout.rightWidth) = (widths.left, widths.right)
      for diff in prepared.values { diff.present(mode) }
      update()
    }
  }

  func setWidths(_ widths: DiffSideSplit.Widths) {
    guard widths.left != layout.leftWidth || widths.right != layout.rightWidth else { return }
    perform { (layout.leftWidth, layout.rightWidth) = (widths.left, widths.right) }
  }

  func dismiss() {
    guard presented != nil else { return }
    guardedHeader?.cancelDiscardGuard()
    guardedHeader = nil
    let hadSelection = lineSelection != nil
    lineSelection = nil
    revertSelectionScroll()
    perform {
      presented = nil
      if hadSelection { update() }
    }
    for diff in prepared.values { diff.dismiss() }
    if hadSelection {
      onLineSelectionChange?(.cleared(compensateScroll: false))
    }
  }

  func close() {
    onChange = nil
    onFocusChange = nil
    onConfirm = nil
    onHeaderPress = nil
    onHeaderMenu = nil
    onCommentMenu = nil
    onStageAction = nil
    onLineSelectionChange = nil
    onDividerDrag = nil
    onDividerReset = nil
    headerFacts = nil
    lineSelection = nil
    progressCache = [:]
    for writes in commentWrites.values { writes.onBand = nil }
    commentWrites = [:]
    endReveal()
    dismiss()
    drainPendingDetach()
    setWatching(false)
    let released = Array(prepared.values)
    prepared = [:]
    for diff in released { detach(diff) }
    stack.close()
  }

  func setWatching(_ on: Bool) {
    guard watching != on else { return }
    watching = on
    if !on {
      guardedHeader?.cancelDiscardGuard()
      guardedHeader = nil
    }
    lead?.setWatching(on)
    for diff in prepared.values {
      if on { diff.beginWatching() } else { diff.endWatching() }
    }
  }

  func settle() {
    for diff in prepared.values { diff.settle() }
  }

  func replaceDocuments(with winners: [URL: EditorDocument]) {
    for diff in prepared.values {
      guard let document = diff.document, let winner = winners[document.url], winner !== document
      else { continue }
      diff.replaceDocument(with: winner)
    }
  }

  func setFiles(_ next: [EditorDiff.Key]) {
    guard shape == .files, next != files else { return }
    var clearedSelection = false
    surfaces.transact {
      perform {
        var nextEntries: [FileEntry] = []
        nextEntries.reserveCapacity(next.count)
        var kept = [Bool](repeating: false, count: entries.count)
        var cursor = 0
        for key in next {
          if let previous = position(of: key, from: &cursor) {
            kept[previous] = true
            nextEntries.append(entries[previous])
          } else {
            nextEntries.append(FileEntry(key: key, header: makeHeader(key)))
          }
        }
        for position in entries.indices where !kept[position] {
          if release(entries[position]) { clearedSelection = true }
        }
        files = next
        entries = nextEntries
        index = Self.positions(of: next)
        stack.setSections(sections(), layout: layout)
        update()
      }
      if clearedSelection {
        onLineSelectionChange?(.cleared(compensateScroll: true))
      }
    }
  }

  private func position(of key: EditorDiff.Key, from cursor: inout Int) -> Int? {
    if cursor < entries.count, entries[cursor].key == key {
      cursor += 1
      return cursor - 1
    }
    guard let found = index[key] else { return nil }
    cursor = found + 1
    return found
  }

  private func release(_ entry: FileEntry) -> Bool {
    let key = entry.key
    if let diff = prepared.removeValue(forKey: key) { pendingDetach.append(diff) }
    entry.header.forget()
    notices[key] = nil
    foldings[key] = nil
    commentWrites.removeValue(forKey: key)?.onBand = nil
    progressCache[key] = nil
    failed.remove(key)
    unsettled.remove(key)
    derivedHeaders.remove(key)
    if revealing == key { revealing = nil }
    if keySection == key { keySection = nil }
    guard lineSelection?.key == key else { return false }
    lineSelection = nil
    return true
  }

  private static func positions(of files: [EditorDiff.Key]) -> [EditorDiff.Key: Int] {
    var positions: [EditorDiff.Key: Int] = [:]
    positions.reserveCapacity(files.count)
    for (position, key) in files.enumerated() {
      precondition(positions.updateValue(position, forKey: key) == nil, "ファイルの列は重ならない")
    }
    return positions
  }

  func redrawLead() {
    if let lead { stack.redrawZone(lead) }
  }

  func prepareToShow() {
    guard presented != nil else { return }
    if let single {
      single.prepareToShow(until: .now() + EditorDocument.firstColorsWait)
      return
    }
    if firstShow == nil {
      guard stack.visibleSections.contains(where: { $0.base is EditorDiff.Key }) else { return }
      let shown = prepareVisibleSections()
      firstShow = (.now() + EditorDocument.firstColorsWait, shown)
    }
    guard let firstShow else { return }
    for key in firstShow.keys { prepared[key]?.prepareToShow(until: firstShow.deadline) }
  }
}
