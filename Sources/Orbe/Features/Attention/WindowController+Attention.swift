import AppKit

extension WindowController {
  func attentionDidUpdate() {
    if model.overlay == .attentionPalette {
      model.attentionPalette?.setRows(attentionStore.rows)
    }
    userOperationMonitor.isActive = session.attention.awaitsOperation
  }

  func jobsDidChange() {
    if model.overlay == .attentionPalette { model.attentionPalette?.reloadJobs() }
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
    p.onOpenJob = { [weak self] job in self?.openJob(job) }
    p.readJobSummary = { [weak session] in session?.attention.jobSummary() }
    p.readJobs = { [weak session] in session?.attention.listedJobs() ?? [] }
    p.workspaceName = { [weak session] id in
      session?.workspaces.first { $0.id == id }?.name ?? ""
    }
    reportVisibility()
    session.attention.refresh()
    p.setRows(attentionStore.rows)
    p.reloadJobs()
    model.attentionPalette = p
    model.overlay = .attentionPalette
    p.focus()
    reconfirmFocusNextTick()
  }

  func focusAttentionRow(_ row: AttentionRow) {
    switch row.source {
    case .tab(let id): focusTab(id, inquirySessionId: row.inquirySessionId)
    case .job(let wait): openConversation(of: wait)
    }
  }

  private func focusTab(_ id: Int, inquirySessionId: String?) {
    guard !model.overlayMustStayOpen, let tab = store.listedTab(id: id) else { return }
    session.select(tab)
    if model.overlay != .none { dismissPalette() }
    guard let inquirySessionId, let body = tab.harnessBody else { return }
    MainActor.assumeIsolated {
      body.requestFocusInquiry(preferredSessionId: inquirySessionId)
    }
  }
}
