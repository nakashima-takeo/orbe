import AppKit
import GhosttyKit
import OrbeEditorCore

final class AppDelegate: NSObject, NSApplicationDelegate {
  enum TerminationState: Equatable {
    case idle
    case confirming
    case shuttingDown
    case readyToTerminate
  }

  private var windowController: WindowController!
  private var menuBarController: MenuBarController?
  private var localCmdTap: CmdDoubleTapMonitor?
  private var globalCmdTap: CmdDoubleTapMonitor?
  private(set) var terminationState: TerminationState = .idle

  var confirmUnsaved: ([EditorDocument], Language) -> Bool = { unsaved, language in
    MainActor.assumeIsolated {
      let response = UnsavedGate.alert(count: unsaved.count, language: language).runAppModal()
      return UnsavedGate.proceed(response, discarding: unsaved)
    }
  }

  var confirmUnsavedStash: (Int, Language) -> Bool = { count, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.stashAlert(count: count, language: language).runAppModal())
    }
  }

  var confirmBusy: (HarnessCloseGate.QuitBusyKind, Language) -> Bool = { kind, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.quitAlert(kind: kind, language: language).runAppModal())
    }
  }

  var hasTerminalProcessForQuit: () -> Bool = {
    ghostty_app_needs_confirm_quit(Ghostty.shared.app)
  }

  var replyToShouldTerminate: (Bool) -> Void = { shouldTerminate in
    NSApp.reply(toApplicationShouldTerminate: shouldTerminate)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    windowController = WindowController()
    windowController.onLanguageChanged = { [weak self] in self?.installMainMenu() }
    installMainMenu()
    windowController.window.bringToFront()
    ControlServer.shared.start(target: windowController)
    menuBarController = MenuBarController(
      store: windowController.attentionStore, windowController: windowController,
      localization: windowController.localization)
    localCmdTap = CmdDoubleTapMonitor(scope: .local) { [weak self] in
      guard let self else { return }
      if let menuBar = self.menuBarController, menuBar.isDropdownOpen {
        menuBar.closeDropdown()
        return
      }
      self.windowController.toggleAttentionPalette()
    }
    syncGlobalCmdTapMonitor()
    windowController.pruneUnusedHarnessAdaptersOnLaunch()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    syncGlobalCmdTapMonitor()
  }

  func applicationDidResignActive(_ notification: Notification) {
    windowController?.keepAppModalAbovePinnedWindow()
  }

  private func syncGlobalCmdTapMonitor() {
    let granted = CmdDoubleTapMonitor.globalMonitoringPermitted
    if granted, globalCmdTap == nil {
      globalCmdTap = CmdDoubleTapMonitor(scope: .global) { [weak self] in
        self?.menuBarController?.showDropdown()
      }
    } else if !granted {
      globalCmdTap = nil
    }
  }

  func installMainMenu() {
    let language = windowController?.localization.language ?? .systemDefault
    let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Orbe"
    let main = MainMenu.build(appName: appName, language: language)
    NSApp.mainMenu = main
    NSApp.servicesMenu = MainMenu.servicesMenu(of: main)
  }

  @objc func checkForUpdates(_ sender: Any?) {
    windowController?.showUpdateCheck()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    handleShouldTerminate(windowController: windowController)
  }

  func handleShouldTerminate(
    windowController target: WindowController?
  ) -> NSApplication.TerminateReply {
    switch terminationState {
    case .readyToTerminate:
      return .terminateNow
    case .confirming:
      return .terminateCancel
    case .shuttingDown:
      return .terminateLater
    case .idle:
      terminationState = .confirming
      guard confirmQuitIfNeeded(windowController: target) else {
        terminationState = .idle
        return .terminateCancel
      }
      ControlServer.shared.stop()
      target?.beginTerminationGuard()
      guard let target, target.needsDeferredHarnessShutdown else {
        terminationState = .readyToTerminate
        return .terminateNow
      }
      terminationState = .shuttingDown
      let task = target.beginShutdownAllHarnesses()
      Task { @MainActor [weak self] in
        await task.value
        self?.completeDeferredTermination()
      }
      return .terminateLater
    }
  }

  @MainActor
  private func completeDeferredTermination() {
    guard terminationState == .shuttingDown else { return }
    terminationState = .readyToTerminate
    replyToShouldTerminate(true)
  }

  private func confirmQuitIfNeeded(windowController target: WindowController?) -> Bool {
    let language = target?.localization.language ?? .systemDefault
    if let unsaved = target?.unsavedDocuments(), !unsaved.isEmpty {
      guard confirmUnsaved(unsaved, language) else { return false }
    }
    target?.settleHarnessStashEditing()
    let unsavedStashCount = MainActor.assumeIsolated {
      target?.harnessConversationStore.unsavedStashCount ?? 0
    }
    if unsavedStashCount > 0 {
      guard confirmUnsavedStash(unsavedStashCount, language) else { return false }
    }
    let hasTerminal = hasTerminalProcessForQuit()
    let harnessCount = target?.activeOrWaitingHarnessConversationCount() ?? 0
    guard
      let busyKind = HarnessCloseGate.quitBusyKind(
        hasTerminal: hasTerminal, harnessCount: harnessCount)
    else { return true }
    return confirmBusy(busyKind, language)
  }

  func applicationWillTerminate(_ notification: Notification) {
    ControlServer.shared.stop()
    windowController?.settleSettingsPaletteEditing()
    MainActor.assumeIsolated { windowController?.finalizeHarnessForTermination() }
    windowController?.flushSave()
  }
}
