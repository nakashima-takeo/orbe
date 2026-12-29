import AppKit
import OrbeEditorCore

extension EditorDiffList {
  var hasStickyHeaderAtTop: Bool {
    guard lead?.coversTop == true else { return true }
    guard let first = stack.visibleSections.first else { return false }
    return first.base is EditorDiff.Key
  }

  func header(of key: EditorDiff.Key) -> DiffHeaderZone? { index[key].map { entries[$0].header } }

  func makeHeader(_ key: EditorDiff.Key) -> DiffHeaderZone {
    DiffHeaderZone(key: key, owner: self)
  }

  fileprivate func deriveHeader(_ key: EditorDiff.Key) -> DiffHeaderValue? {
    let value = headerValue(key)
    if value != nil { derivedHeaders.insert(key) }
    return value
  }

  func headerValue(_ key: EditorDiff.Key) -> DiffHeaderValue? {
    guard let facts = headerFacts?(key, prepared[key], shape) ?? nil else { return nil }
    return DiffHeaderValue(
      header: facts.header, lineCounts: facts.lineCounts, navigation: facts.navigation,
      unresolvedCount: facts.unresolvedCount, stageState: facts.stageState,
      style: key.kind.headerStyle,
      collapsed: shape == .files ? isCollapsed(key) : nil,
      rulesTop: shape == .files && (index[key] != 0 || lead?.rulesFirstHeader == true),
      language: surfaces.language())
  }

  func headerDidPress(_ key: EditorDiff.Key, _ control: DiffHeaderControl) {
    switch control {
    case .toggle: setCollapsed(!isCollapsed(key), of: key)
    case .openFile:
      if shape == .files, let document = prepared[key]?.document,
        lenders[ObjectIdentifier(document)] != nil
      {
        handingOver.insert(ObjectIdentifier(document))
      }
      onHeaderPress?(key, control)
    case .unstageFile:
      guardedHeader = header(of: key)
      onHeaderPress?(key, control)
    case .back, .path, .check, .viewed, .stageFile, .discardFile:
      onHeaderPress?(key, control)
    }
  }

  func refreshHeaders() {
    guard headerFacts != nil else { return }
    headerTracking += 1
    let generation = headerTracking
    let nearby = stack.nearbySections.compactMap { $0.base as? EditorDiff.Key }
    withObservationTracking {
      for key in derivedHeaders.union(nearby) { refreshHeader(key) }
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.headerTracking == generation else { return }
        self.refreshHeaders()
      }
    }
  }

  func refreshHeader(_ key: EditorDiff.Key) {
    guard let zone = header(of: key) else { return }
    zone.update(headerValue(key))
    if zone.value != nil { derivedHeaders.insert(key) }
  }
}

extension EditorDiffList: DiffHeaderZoneOwner {
  func deriveValue(of zone: DiffHeaderZone) -> DiffHeaderValue? { deriveHeader(zone.key) }

  func redraw(_ zone: DiffHeaderZone) { stack.redrawZone(zone) }

  func header(_ zone: DiffHeaderZone, didPress control: DiffHeaderControl) {
    headerDidPress(zone.key, control)
  }

  func menu(of zone: DiffHeaderZone) -> NSMenu? { onHeaderMenu?(zone.key) }

  func guardHost(of zone: DiffHeaderZone, for control: DiffHeaderControl) -> DiffHeaderZone
    .GuardHost?
  {
    guard let window = stack.view.window,
      let frame = stack.buttonFrame(of: AnyHashable(control), in: zone)
    else { return nil }
    return DiffHeaderZone.GuardHost(window: window, view: stack.view, viewFrame: frame)
  }
}
