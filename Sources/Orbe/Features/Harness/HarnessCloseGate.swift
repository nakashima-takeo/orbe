import AppKit

/// アプリ終了・タブ閉鎖・workspace 削除時の確認アラート組立。
enum HarnessCloseGate {
  enum Scope {
    case tab
    case workspace
  }

  enum QuitBusyKind: Equatable {
    case terminalOnly
    case harnessOnly
    case both
  }

  static func quitBusyKind(hasTerminal: Bool, harnessCount: Int) -> QuitBusyKind? {
    let hasHarness = harnessCount > 0
    return switch (hasTerminal, hasHarness) {
    case (false, false): nil
    case (true, false): .terminalOnly
    case (false, true): .harnessOnly
    case (true, true): .both
    }
  }

  @MainActor
  static func quitAlert(kind: QuitBusyKind, language: Language) -> NSAlert {
    let alert = NSAlert()
    switch kind {
    case .terminalOnly:
      alert.messageText = L10n.string(.quitConfirmTitle, language)
      alert.informativeText = L10n.string(.quitConfirmMessage, language)
    case .harnessOnly:
      alert.messageText = L10n.string(.quitConfirmHarnessTitle, language)
      alert.informativeText = L10n.string(.quitConfirmHarnessMessage, language)
    case .both:
      alert.messageText = L10n.string(.quitConfirmBothTitle, language)
      alert.informativeText = L10n.string(.quitConfirmBothMessage, language)
    }
    alert.addButton(withTitle: L10n.string(.quitConfirmQuit, language))
    alert.addButton(withTitle: L10n.string(.quitConfirmCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  @MainActor
  static func closeAlert(count: Int, scope: Scope, language: Language) -> NSAlert {
    let alert = NSAlert()
    let confirmKey: L10nKey
    switch scope {
    case .tab:
      alert.messageText = L10n.string(.harnessCloseConfirmTabTitle, language)
      alert.informativeText = L10n.string(.harnessCloseConfirmTabMessage, language)
      confirmKey = .harnessCloseConfirmClose
    case .workspace:
      alert.messageText =
        count == 1
        ? L10n.string(.harnessCloseConfirmWorkspaceTitleOne, language)
        : L10n.format(.harnessCloseConfirmWorkspaceTitleOther, language, count)
      alert.informativeText = L10n.string(.harnessCloseConfirmWorkspaceMessage, language)
      confirmKey = .harnessCloseConfirmRemoveWorkspace
    }
    let confirm = alert.addButton(withTitle: L10n.string(confirmKey, language))
    confirm.hasDestructiveAction = true
    alert.addButton(withTitle: L10n.string(.commonCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  /// 保存されていない Stash を失う操作（タブ閉鎖・workspace 削除・終了で共通）の確認。
  @MainActor
  static func stashAlert(count: Int, language: Language) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = L10n.format(.harnessStashDiscardConfirmTitle, language, count)
    alert.informativeText = L10n.string(.harnessStashDiscardConfirmMessage, language)
    let confirm = alert.addButton(
      withTitle: L10n.string(.harnessStashDiscardConfirmProceed, language))
    confirm.hasDestructiveAction = true
    alert.addButton(withTitle: L10n.string(.commonCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  static func shouldProceed(_ response: NSApplication.ModalResponse) -> Bool {
    response == .alertFirstButtonReturn
  }
}
