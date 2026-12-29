import AppKit
import OrbeEditorCore

extension EditorDiffList {
  func perform(_ body: () -> Void) {
    surfaces.transact {
      batching += 1
      body()
      if batching == 1 {
        repeat {
          needsCommit = false
          commitSections()
        } while needsCommit || !unsettled.isEmpty
        drainPendingDetach()
      } else {
        needsCommit = true
      }
      batching -= 1
    }
    if batching == 0 {
      onChange?()
    }
  }

  func commitSections() {
    let keys = unsettled.union(prepared.keys)
    unsettled = []
    let mounted = prepared.keys.flatMap { key -> [any TextSurface] in
      switch body(of: key) {
      case .surface(let surface): [surface]
      case .pair(let left, let right): [left, right]
      case .none, .picture, .space: []
      }
    }
    var next: [ObjectIdentifier: EditorDocument] = [:]
    for document in documents where mounted.contains(where: { $0 === document.surface }) {
      next[ObjectIdentifier(document)] = document
    }
    let leaving = lenders.filter { next[$0.key] == nil }.map { _, lender in
      (lender, lender.document.surface.readingPosition)
    }
    for key in keys { prepared[key]?.surfacesWillMove(keeping: mounted) }
    let borrowed = next.filter { lenders[$0.key] == nil }.map { key, document in
      let lender = documentStack(document)
      lenders[key] = lender
      return lender.lend()
    }
    stack.updateSections(keys.compactMap(section(of:)), layout: layout)
    for (lender, shownTop) in leaving {
      lenders[ObjectIdentifier(lender.document)] = nil
      let handsOver =
        shape == .single || handingOver.remove(ObjectIdentifier(lender.document)) != nil
      lender.giveBack(top: handsOver ? shownTop : nil)
    }
    for filesTop in borrowed {
      if let single, single.placement == .placed {
        single.carried = .reading(filesTop)
        single.viewportDidChange()
      }
    }
    for surface in mounted { surface.host = surfaceHost }
    settleKey()
  }

  func sections() -> [StackSection] {
    var list: [StackSection] = []
    list.reserveCapacity(entries.count + 1)
    if let lead { list.append(StackSection(id: AnyHashable(LeadSection()), body: .picture(lead))) }
    let offset = list.count
    let space = StackSection.Body.space(estimatedHeight: Theme.Layout.editorDiffEstimate)
    for entry in entries {
      list.append(section(of: entry, body: entry.collapsed ? .none : space))
    }
    for key in prepared.keys {
      guard let position = index[key] else { continue }
      list[offset + position] = section(of: entries[position], body: body(of: key))
    }
    return list
  }

  func section(of key: EditorDiff.Key) -> StackSection? {
    index[key].map { section(of: entries[$0], body: body(of: key)) }
  }

  private func section(of entry: FileEntry, body: StackSection.Body) -> StackSection {
    StackSection(
      id: entry.id,
      header: StackSection.Header(
        zone: entry.header, height: Theme.Layout.editorDiffHeader,
        shadow: shape == .single ? .always : .whenStuck),
      body: body)
  }

  func body(of key: EditorDiff.Key) -> StackSection.Body {
    if isCollapsed(key) { return .none }
    let space = StackSection.Body.space(estimatedHeight: Theme.Layout.editorDiffEstimate)
    guard let mode = presented, let diff = prepared[key] else { return space }
    switch diff.content {
    case .loading:
      return space
    case .unavailable(let reason):
      let notice = reason.notice(key.kind)
      if notices[key]?.key != notice {
        notices[key] = DiffNoticeZone(notice, language: surfaces.language())
      }
      return notices[key].map { .picture($0) } ?? space
    case .ready:
      guard let new = diff.newSurface else { return space }
      if mode == .side, let old = diff.oldSurface { return .pair(left: old, right: new) }
      return .surface(new)
    }
  }

  func settleKey() {
    let current = stack.keySurface
    let field = keyDiff?.comments?.primaryField
    if field == nil { keyComposer = nil }
    if let field, field.composer !== keyComposer || current == nil, isMounted(field.surface) {
      keyComposer = field.composer
      if field.surface !== current { stack.keySurface = field.surface }
      return
    }
    guard current == nil else { return }
    guard !stack.isGliding else { return }
    if let diff = keyDiff {
      let left = keyIsLeft && presented == .side ? diff.oldSurface : nil
      if let surface = left ?? diff.newSurface, isMounted(surface) {
        stack.keySurface = surface
        return
      }
    }
    if let keySection, awaitsDiff(of: keySection) { return }
    if let surface = firstVisibleKeySurface() { stack.keySurface = surface }
  }

  private func firstVisibleKeySurface() -> (any TextSurface)? {
    for id in stack.visibleSections {
      guard let key = id.base as? EditorDiff.Key, !isCollapsed(key) else { continue }
      if awaitsDiff(of: key) { return nil }
      guard let diff = prepared[key], diff.content == .ready, let surface = diff.newSurface else {
        continue
      }
      return isMounted(surface) ? surface : nil
    }
    return nil
  }

  private func awaitsDiff(of key: EditorDiff.Key) -> Bool {
    guard !isCollapsed(key), !failed.contains(key) else { return false }
    return prepared[key].map { $0.content == .loading } ?? true
  }

  func isMounted(_ surface: any TextSurface) -> Bool {
    guard presented != nil else { return false }
    return prepared.contains { key, diff in
      !isCollapsed(key) && diff.content == .ready
        && (diff.newSurface === surface || (presented == .side && diff.oldSurface === surface))
    }
  }

  private func cancelPendingReveal() {
    revealing = nil
    pendingReveal = nil
    for diff in prepared.values { diff.userDidInput() }
  }

  func clearKeySection() {
    keySection = nil
    keyIsLeft = false
    keyComposer = nil
  }

  private struct LeadSection: Hashable {}
}

extension EditorDiffList: SurfaceStackDelegate {
  func stackDidChangeSections(_ stack: any SurfaceStack) {
    let nearby = Set(stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    for key in derivedHeaders.subtracting(nearby) { header(of: key)?.forget() }
    derivedHeaders.formIntersection(nearby)
    perform { update() }
    refreshHeaders()
  }

  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {
    guard let surface = stack.keySurface else { return }
    for (key, diff) in prepared {
      if diff.newSurface === surface || diff.oldSurface === surface {
        keySection = key
        keyIsLeft = diff.oldSurface === surface
        if diff.document != nil || shape == .files { onChange?() }
        return
      }
    }
  }

  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {
    cancelPendingReveal()
  }

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {
    onDividerDrag?(left)
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    onDividerReset?()
  }

  func stackDidEndGlide(_ stack: any SurfaceStack) {
    perform { update() }
  }

  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {
    if lineSelection != nil { clearLineSelection() }
  }
}
