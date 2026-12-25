import AppKit
import OrbeSound

extension WindowController {
  func refreshAttentionSnapshot() {
    attentionStore.apply(rows: AttentionSnapshot.rows(of: workspaces, localization: localization))
    if model.overlay == .attentionPalette {
      model.attentionPalette?.setRows(attentionStore.rows)
    }
  }

  func toggleAttentionPalette() {
    guard !model.overlay.isModal, model.overlay != .help else { return }
    if model.overlay == .attentionPalette {
      dismissPalette()
    } else {
      showAttentionPalette()
    }
  }

  func showAttentionPalette() {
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

  func deliver(_ notification: ChromeNotification) {
    playNotificationSound(notification)
    attentionStore.noteTransient(
      notification.row,
      dwell: TimeInterval(notification.settings[SettingKeys.menuBarNotificationDuration]))
  }

  struct ChromeNotification {
    let row: AttentionRow
    let settings: EffectiveSettings

    var soundEvent: AgentSoundEvent? { AgentSoundEvent(rawValue: row.state) }
  }

  func agentNotification(for tab: WorkspaceTab) -> ChromeNotification? {
    if let visibleTab, tab === visibleTab { return nil }
    guard tab.activated, let status = tab.agentStatus,
      let ws = workspaces.first(where: { ws in ws.tabs.contains { $0 === tab } })
    else { return nil }
    let row = AttentionRow(
      tabId: tab.id,
      workspaceName: ws.name,
      tabTitle: tab.displayTitle(workspaceRoot: ws.rootPath),
      state: status.state,
      message: status.state == "working" ? nil : status.message?.resolve(with: localization),
      stateChangedAt: status.stateChangedAt,
      inquirySessionId: status.inquirySessionId,
      inquiryCount: status.inquiryCount)
    return ChromeNotification(
      row: row, settings: settingsStore.effective(override: ws.settingsOverride))
  }
}
