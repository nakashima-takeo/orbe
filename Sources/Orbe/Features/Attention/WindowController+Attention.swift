import AppKit

extension WindowController {
  func refreshAttentionSnapshot() {
    session.attention.refresh()
    attentionStore.apply(jobWaits: jobWaitRows)
    if model.overlay == .attentionPalette {
      model.attentionPalette?.setRows(attentionStore.rows)
    }
  }

  func toggleAttentionPalette() {
    guard !model.overlayMustStayOpen, model.overlay != .help else { return }
    if model.overlay == .attentionPalette {
      dismissPalette()
    } else {
      showAttentionPalette()
    }
  }

  func showAttentionPalette() {
    guard !model.overlayMustStayOpen else { return }
    if model.overlay == .attentionPalette {
      model.attentionPalette?.focus()
      return
    }
    let p = AttentionPaletteModel(localization: localization)
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    p.onFocusRow = { [weak self] row in self?.focusAttentionRow(row) }
    p.setRows(attentionStore.rows)
    model.attentionPalette = p
    model.overlay = .attentionPalette
    p.focus()
    reconfirmFocusNextTick()
  }

  func focusAttentionRow(_ row: AttentionRow) {
    guard !model.overlayMustStayOpen, case .success = controlFocusTab(tabId: row.tabId)
    else { return }
    if model.overlay != .none { dismissPalette() }
    guard let requestedSessionId = row.inquirySessionId,
      let body = controlResolveTab(row.tabId)?.harnessBody
    else { return }
    MainActor.assumeIsolated {
      body.requestFocusInquiry(preferredSessionId: requestedSessionId)
    }
  }
}
