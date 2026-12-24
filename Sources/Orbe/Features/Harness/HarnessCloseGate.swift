import AppKit

/// アプリ終了・タブ閉鎖・workspace 削除時の確認アラート組立。
enum HarnessCloseGate {
  enum Scope {
    case tab
    case workspace
  }

  /// workspace を削除すると失われるジョブの数。
  struct WorkspaceJobs: Equatable {
    /// 中断される実行。
    var running = 0
    /// 履歴ごと消える、登録したジョブ。
    var registered = 0

    var isEmpty: Bool { running == 0 && registered == 0 }
  }

  /// 終了すると中断されるもの。
  enum BusyKind: Equatable {
    case terminal
    case harness
    case job
  }

  static func busyKinds(hasTerminal: Bool, harnessCount: Int, jobCount: Int) -> [BusyKind] {
    var kinds: [BusyKind] = []
    if hasTerminal { kinds.append(.terminal) }
    if harnessCount > 0 { kinds.append(.harness) }
    if jobCount > 0 { kinds.append(.job) }
    return kinds
  }

  /// `kinds` は 1 つ以上。
  @MainActor
  static func quitAlert(_ kinds: [BusyKind], language: Language) -> NSAlert {
    let alert = NSAlert()
    describe(
      kinds.map { kind in
        switch kind {
        case .terminal: (.quitConfirmTitle, L10n.string(.quitConfirmMessage, language))
        case .harness: (.quitConfirmHarnessTitle, L10n.string(.quitConfirmHarnessMessage, language))
        case .job: (.quitConfirmJobTitle, L10n.string(.quitConfirmJobMessage, language))
        }
      }, orTogether: .quitConfirmMultipleTitle, in: alert, language)
    alert.addButton(withTitle: L10n.string(.quitConfirmQuit, language))
    alert.addButton(withTitle: L10n.string(.quitConfirmCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  /// 1 種類ならその見出しと説明を、2 種類以上なら、まとめた見出しの下に、それぞれの説明を並べる。
  @MainActor
  private static func describe(
    _ items: [(title: L10nKey, message: String)], orTogether title: L10nKey, in alert: NSAlert,
    _ language: Language
  ) {
    alert.messageText = L10n.string(items.count == 1 ? items[0].title : title, language)
    alert.informativeText = items.map(\.message).joined(separator: "\n")
  }

  /// `count` は中断される会話の数。`jobs` が空なら、1 以上。
  @MainActor
  static func closeAlert(
    count: Int, jobs: WorkspaceJobs = WorkspaceJobs(), scope: Scope, language: Language
  ) -> NSAlert {
    let alert = NSAlert()
    let confirmKey: L10nKey
    switch scope {
    case .tab:
      alert.messageText = L10n.string(.harnessCloseConfirmTabTitle, language)
      alert.informativeText = L10n.string(.harnessCloseConfirmTabMessage, language)
      confirmKey = .harnessCloseConfirmClose
    case .workspace:
      var items: [(title: L10nKey, message: String)] = []
      if count > 0 {
        items.append(
          (
            .harnessCloseConfirmWorkspaceTitleOne,
            L10n.string(.harnessCloseConfirmWorkspaceMessage, language)
          ))
      }
      if jobs.running > 0 {
        items.append(
          (.jobCloseConfirmWorkspaceTitle, L10n.string(.jobCloseConfirmWorkspaceMessage, language)))
      }
      if jobs.registered > 0 {
        items.append(
          (
            .registeredJobRemoveConfirmTitle,
            L10n.format(.registeredJobRemoveConfirmMessage, language, jobs.registered)
          ))
      }
      describe(items, orTogether: .closeConfirmWorkspaceMultipleTitle, in: alert, language)
      if count > 1, jobs.isEmpty {
        alert.messageText = L10n.format(.harnessCloseConfirmWorkspaceTitleOther, language, count)
      }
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
