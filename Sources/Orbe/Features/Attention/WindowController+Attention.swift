import AppKit
import OrbeSound

extension WindowController {
  func refreshAttentionSnapshot() {
    attentionStore.apply(rows: AttentionSnapshot.rows(of: workspaces, localization: localization))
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

  func deliver(_ notification: ChromeNotification) {
    playNotificationSound(notification)
    showTransient(notification)
  }

  func showTransient(_ notification: ChromeNotification) {
    attentionStore.noteTransient(
      notification.content,
      dwell: TimeInterval(notification.settings[SettingKeys.menuBarNotificationDuration]))
  }

  struct ChromeNotification {
    let content: AttentionStore.TransientContent
    let settings: EffectiveSettings

    var soundEvent: AgentSoundEvent? {
      switch content {
      case .tab(let row): AgentSoundEvent(rawValue: row.state)
      case .job(let notice, _, _): notice.wait == nil ? .done : .waiting
      }
    }
  }

  func agentNotification(for tab: WorkspaceTab) -> ChromeNotification? {
    if let visibleTab, tab === visibleTab { return nil }
    guard tab.activated, let status = tab.attentionStatus,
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
      content: .tab(row), settings: settingsStore.effective(override: ws.settingsOverride))
  }
}
