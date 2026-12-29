import Foundation
import OrbeEditorCore

extension EditorSession {
  struct DiffSlotState {
    var heldList: (id: DiffListID, list: EditorDiffList)?
    var single: EditorDiffList?
    var pinnedReturnList: DiffListID?
  }

  enum DiffReturn: Equatable {
    case fixed(DiffListID)
    case dynamic(keeping: DiffListID?)

    var pinnedList: DiffListID? {
      if case .fixed(let id) = self { return id }
      return nil
    }

    var keptList: DiffListID? {
      switch self {
      case .fixed(let id): id
      case .dynamic(let keeping): keeping
      }
    }
  }

  func diffMode(on screen: EditorScreen) -> DiffMode {
    activeModes[screen] ?? .primary
  }

  func activeSlot(on screen: EditorScreen) -> DiffSlot? {
    switch (screen, diffMode(on: screen)) {
    case (.changes, .primary): .changes
    case (.changes, .commits): .changesCommit
    case (.pullRequest, .primary): .pullRequest
    case (.pullRequest, .commits): .pullRequestCommit
    case (.files, _): nil
    }
  }

  func selectDiffMode(_ mode: DiffMode, on screen: EditorScreen) {
    guard screen != .files, diffMode(on: screen) != mode else { return }
    activeModes[screen] = mode
    onChange?()
  }

  @discardableResult
  func openDiff(
    _ id: EditorDiff.Key, returnTo target: DiffReturn = .dynamic(keeping: nil),
    activatesMode: Bool = true
  ) throws -> EditorDiff {
    let slot = id.kind.slot
    let pinned = slot == .changes ? target.pinnedList : nil
    let kept = target.keptList
    let modeChanged = activatesMode && diffMode(on: slot.screen) != slot.mode
    if let current = diff(in: slot), current.id == id {
      let pinChanged = slot == .changes && pinnedReturnList(in: slot) != pinned
      if slot == .changes { slots[slot, default: DiffSlotState()].pinnedReturnList = pinned }
      let released = releaseHeldList(in: slot, unless: kept)
      if activatesMode { activeModes[slot.screen] = slot.mode }
      if released || pinChanged || modeChanged { onChange?() }
      return current
    }
    let made = try makeDiffList(.single, lead: nil, files: [id], slot: slot)
    setSingle(made, in: slot, pinnedReturnList: pinned)
    releaseHeldList(in: slot, unless: kept)
    if activatesMode { activeModes[slot.screen] = slot.mode }
    onChange?()
    guard let diff = made.single else { preconditionFailure("個別の差分の並びは区画の差分を持つ") }
    return diff
  }

  @discardableResult
  func showDiffList(
    _ id: DiffListID, files: [EditorDiff.Key], lead: (any EditorDiffLead)?
  ) throws -> EditorDiffList {
    let slot = id.slot
    let list: EditorDiffList
    if let held = heldDiffList(in: slot), held.id == id {
      list = held.list
      list.setFiles(files)
    } else {
      list = try makeDiffList(.files, lead: lead, files: files, slot: slot)
      let previous = heldDiffList(in: slot)?.list
      setHeldList((id, list), in: slot)
      previous?.close()
    }
    setSingle(nil, in: slot)
    activeModes[slot.screen] = slot.mode
    onChange?()
    return list
  }

  func heldDiffList(in slot: DiffSlot) -> (id: DiffListID, list: EditorDiffList)? {
    slots[slot]?.heldList
  }

  func heldDiffList(on screen: EditorScreen) -> (id: DiffListID, list: EditorDiffList)? {
    activeSlot(on: screen).flatMap(heldDiffList(in:))
  }

  func pinnedReturnList(in slot: DiffSlot) -> DiffListID? {
    slots[slot]?.pinnedReturnList
  }

  func pinnedReturnList(on screen: EditorScreen) -> DiffListID? {
    activeSlot(on: screen).flatMap(pinnedReturnList(in:))
  }

  func diffList(in slot: DiffSlot) -> EditorDiffList? {
    slots[slot]?.single ?? slots[slot]?.heldList?.list
  }

  func diffList(on screen: EditorScreen) -> EditorDiffList? {
    activeSlot(on: screen).flatMap(diffList(in:))
  }

  func diff(in slot: DiffSlot) -> EditorDiff? { diffList(in: slot)?.single }

  func diff(on screen: EditorScreen) -> EditorDiff? { diffList(on: screen)?.single }

  func commitOid(in slot: DiffSlot) -> String? {
    if case .commit(let commit)? = diff(in: slot)?.id.kind { return commit.oid }
    if case .commit(let oid, _)? = heldDiffList(in: slot)?.id { return oid }
    return nil
  }

  var pullRequestState: PullRequestState? {
    if case .pullRequest(let state)? = diff(in: .pullRequest)?.id.kind { return state }
    if case .pullRequestOverview(let state)? = heldDiffList(in: .pullRequest)?.id { return state }
    if case .commit(let commit)? = diff(in: .pullRequestCommit)?.id.kind {
      return commit.origin.pullRequestState
    }
    if case .commit(_, let origin)? = heldDiffList(in: .pullRequestCommit)?.id {
      return origin.pullRequestState
    }
    return nil
  }

  var changesDiffLists: [EditorDiffList] {
    guard let state = slots[.changes] else { return [] }
    return [state.heldList?.list, state.single].compactMap { $0 }
  }

  var diffDocuments: [EditorDocument] {
    var seen = Set<ObjectIdentifier>()
    return changesDiffLists.flatMap(\.documents).filter {
      seen.insert(ObjectIdentifier($0)).inserted
    }
  }

  func remakeDiffs(
    using document: EditorDocument, where isStale: (EditorDiff) -> Bool = { _ in true }
  ) {
    for list in changesDiffLists {
      guard let diff = list.diff(using: document), isStale(diff), !list.remake(diff.id) else {
        continue
      }
      setSingle(nil, in: .changes)
    }
  }

  func closeDiff(in slot: DiffSlot) {
    guard diffList(in: slot) != nil else { return }
    setSingle(nil, in: slot)
    releaseHeldList(in: slot, unless: nil)
    onChange?()
  }

  func closeDiff(on screen: EditorScreen) {
    if closeSlots(on: screen) { onChange?() }
  }

  @discardableResult
  func resetDiffs(on screen: EditorScreen) -> Bool {
    var changed = closeSlots(on: screen)
    if screen != .files, diffMode(on: screen) != .primary {
      activeModes[screen] = .primary
      changed = true
    }
    if changed { onChange?() }
    return changed
  }

  private func closeSlots(on screen: EditorScreen) -> Bool {
    var closed = false
    for slot in DiffSlot.allCases where slot.screen == screen && diffList(in: slot) != nil {
      setSingle(nil, in: slot)
      releaseHeldList(in: slot, unless: nil)
      closed = true
    }
    return closed
  }

  func setSingle(
    _ list: EditorDiffList?, in slot: DiffSlot, pinnedReturnList: DiffListID? = nil
  ) {
    let previous = slots[slot]?.single
    slots[slot, default: DiffSlotState()].single = list
    if slot == .changes {
      slots[slot, default: DiffSlotState()].pinnedReturnList =
        list == nil ? nil : pinnedReturnList
    }
    previous?.close()
  }

  func setHeldList(_ entry: (id: DiffListID, list: EditorDiffList)?, in slot: DiffSlot) {
    slots[slot, default: DiffSlotState()].heldList = entry
  }

  @discardableResult
  func releaseHeldList(in slot: DiffSlot, unless kept: DiffListID?) -> Bool {
    guard let held = heldDiffList(in: slot), held.id != kept else { return false }
    setHeldList(nil, in: slot)
    held.list.close()
    return true
  }

  func releaseDiffs() {
    for slot in DiffSlot.allCases {
      setSingle(nil, in: slot)
      releaseHeldList(in: slot, unless: nil)
    }
    activeModes = [:]
  }

  func makeDiffList(
    _ shape: EditorDiffList.Shape, lead: (any EditorDiffLead)?, files: [EditorDiff.Key],
    slot: DiffSlot
  ) throws -> EditorDiffList {
    let list = try EditorDiffList(
      shape: shape, lead: lead, files: files, usesActionGutter: slot == .changes,
      surfaces: surfaces,
      documentStack: { [unowned self] in documentStack(of: $0) },
      makeDiff: { [unowned self] id in
        try EditorDiff(id: id, documents: diffSideDocuments, surfaces: surfaces)
      })
    list.onRelease = { [weak self] diff in self?.release(diff.document) }
    return list
  }

  var diffSideDocuments: EditorDiff.Documents {
    EditorDiff.Documents(
      open: { [unowned self] url in try document(for: url) },
      switched: { [weak self] previous in self?.diffDocumentSwitched(from: previous) })
  }

  func diffDocumentSwitched(from previous: EditorDocument?) {
    release(previous)
    onChange?()
  }
}
