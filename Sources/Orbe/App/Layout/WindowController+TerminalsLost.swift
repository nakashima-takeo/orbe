import AppKit

extension WindowController {
  func showReopenedNotice() {
    guard !isShowingReopenedNotice else { return }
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
