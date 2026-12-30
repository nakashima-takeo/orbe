import AppKit

extension WindowController {
  func wireTerminals() {
    terminals.onListed = { [weak self] in
      self?.reconcile(with: $0, isRemainingHost: $1)
    }
    terminals.onUnavailable = { [weak self] in self?.beginAwaitingWork() }
    terminals.onLost = { [weak self] showsNotice in
      self?.reopenLostTerminals(showsNotice: showsNotice)
    }
  }

  private func reopenLostTerminals(showsNotice: Bool) {
    guard !isTerminatingHarness else { return }
    let lost = store.allTabs().map(\.tab).filter { $0.terminalBody?.terminal.status == .lost }
    guard !lost.isEmpty else { return }
    let ended = lost.compactMap { $0.returnToDormant(with: terminals.makeTerminal(for: $0.id)) }
    releaseTabFaces(of: lost)
    reconcileTabFaces()
    ended.forEach { $0.close() }
    if lost.contains(where: { $0 === current.selectedTab }) {
      renderSelection()
    } else {
      reconcileContent()
      refreshChrome()
      scheduleHiddenWakes(for: current)
    }
    scheduleSave()
    if showsNotice, presentsUI, !isShowingReopenedNotice {
      isReopenedNoticePending = true
      showPendingReopenedNotice()
    }
  }

  func showPendingReopenedNotice() {
    guard isReopenedNoticePending, window.isOpen else { return }
    isReopenedNoticePending = false
    isShowingReopenedNotice = true
    MainActor.assumeIsolated {
      TerminalsReopenedAlert.make(language: localization.language)
        .beginSheetModal(for: window) { [weak self] _ in self?.isShowingReopenedNotice = false }
    }
  }
}

@MainActor
enum TerminalsReopenedAlert {
  static func make(language: Language) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = L10n.string(.terminalsReopenedTitle, language)
    alert.informativeText = L10n.string(.terminalsReopenedMessage, language)
    alert.addButton(withTitle: L10n.string(.terminalsReopenedOK, language))
    alert.window.preventsApplicationTerminationWhenModal = false
    return alert
  }
}
