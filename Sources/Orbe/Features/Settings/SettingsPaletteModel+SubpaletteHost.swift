import Foundation

extension SettingsPaletteModel {
  var subpaletteSelectedIndex: Int { render.selected }

  func isSubpaletteRowEnabled(at index: Int) -> Bool {
    render.rows.indices.contains(index) && render.rows[index].enabled
  }

  func assign(_ change: SettingChange, scope targetScope: SettingsScope) {
    values.apply(change, scope: targetScope)
    onApply(change, targetScope)
  }

  func rebuildSubpalette() {
    guard let controller = activeSubpalette else {
      render.rows = []
      return
    }
    currentRowIndex = MainActor.assumeIsolated {
      controller.render(into: render)
    }
  }

  func rebuildFromSubpalette(refocus: Bool) {
    guard case .subpalette = mode, activeSubpalette != nil else { return }
    rebuild()
    if let preferred = currentRowIndex {
      render.place(preferred)
      render.clampSelection()
    }
    if refocus {
      focus()
    }
  }

  func syncSubpaletteChrome() {
    guard case .subpalette = mode, let controller = activeSubpalette else { return }
    MainActor.assumeIsolated {
      controller.syncChrome(into: render)
    }
  }

  func leaveActiveSubpalette() {
    render.clearScrollEdgeRequest()
    guard let controller = activeSubpalette else { return }
    activeSubpalette = nil
    MainActor.assumeIsolated {
      controller.willLeave()
    }
  }

  func settleSubpalette() {
    leaveActiveSubpalette()
    MainActor.assumeIsolated { harnessSession?.extensionSummary.cancel() }
  }

  func startHarnessExtensionScan() {
    MainActor.assumeIsolated { harnessSession?.extensionSummary.startInitialLoadIfNeeded() }
  }

  func bindHarnessExtensionSummary() {
    MainActor.assumeIsolated {
      harnessSession?.extensionSummary.onChange = { [weak self] in
        guard let self, case .root = self.mode else { return }
        self.rebuild()
      }
    }
  }

  func leaveSubpaletteToRoot() {
    setMode(.root, select: rootRowIndex(for: rootRowBeforeDrill))
  }

  func dismissFromSubpalette() {
    settleSubpalette()
    onDismiss()
  }

  func activateSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleActivate() }
  }

  func leftArrowSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleLeft() }
  }

  func rightArrowSubpalette() -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleRight() }
  }

  func deleteKeySubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleDelete() }
  }

  func optionArrowSubpalette(up: Bool) -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated {
      up ? controller.handleOptionUp() : controller.handleOptionDown()
    }
  }

  func toggleScopeFromSubpalette() {
    values.toggleScope()
    rebuildFromSubpalette(refocus: false)
  }

  func handleTabSubpalette(forward: Bool) -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleTab(forward: forward) }
  }

  func tapSubpaletteSegment(_ index: Int) {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleTapSegment(index) }
  }

  func escapeSubpalette() -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleEscape() }
  }

  func queryChangedSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleQueryChange() }
  }
}
