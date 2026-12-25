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
  private var jobRunner: JobRunner?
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

  var confirmBusy: ([HarnessCloseGate.BusyKind], Language) -> Bool = { kinds, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.quitAlert(kinds, language: language).runAppModal())
    }
  }

  var shutdownLimit: TimeInterval = 10

  var hasTerminalProcessForQuit: () -> Bool = {
    ghostty_app_needs_confirm_quit(Ghostty.shared.app)
  }

  var replyToShouldTerminate: (Bool) -> Void = { shouldTerminate in
    NSApp.reply(toApplicationShouldTerminate: shouldTerminate)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    windowController = WindowController()
    MainActor.assumeIsolated { startJobRunner() }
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
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    windowController.pruneUnusedHarnessAdaptersOnLaunch()
  }

  @MainActor
  private func startJobRunner() {
    let runner = JobRunner(
      extensionCatalog: { [weak windowController] in
        windowController?.harnessRuntimeCatalog(workspaceId: $0)
      },
      workspaceFolder: { [weak windowController] id in
        windowController?.workspaces.first { $0.id == id }?.rootPath
      },
      windowUsage: { [weak windowController] in
        windowController?.windowUsage() ?? WorktreeUsage()
      }, harness: JobConversations(windowController.harnessRuntime))
    jobRunner = runner
    ControlServer.shared.jobs = runner
    windowController.connectJobs(runner)
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    syncGlobalCmdTapMonitor()
    remindOfJobs(isFrontmost: true)
  }

  @objc private func didWake() { remindOfJobs(isFrontmost: false) }

  private func remindOfJobs(isFrontmost: Bool) {
    DispatchQueue.main.async { [weak self] in
      self?.windowController?.remindOfJobs(isFrontmost: isFrontmost)
    }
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
    handleShouldTerminate(windowController: windowController, jobRunner: jobRunner)
  }

  func handleShouldTerminate(
    windowController target: WindowController?, jobRunner: JobRunner?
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
      guard confirmQuitIfNeeded(windowController: target, jobRunner: jobRunner) else {
        terminationState = .idle
        return .terminateCancel
      }
      ControlServer.shared.stop()
      target?.beginTerminationGuard()
      let stops = beginShutdown(windowController: target, jobRunner: jobRunner)
      guard !stops.isEmpty else {
        terminationState = .readyToTerminate
        return .terminateNow
      }
      terminationState = .shuttingDown
      let limitTimer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
      limitTimer.schedule(deadline: .now() + shutdownLimit, leeway: .nanoseconds(0))
      limitTimer.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.completeDeferredTermination() }
      }
      limitTimer.resume()
      Task { @MainActor [weak self] in
        for stop in stops { await stop.value }
        limitTimer.cancel()
        self?.completeDeferredTermination()
      }
      return .terminateLater
    }
  }

  private func beginShutdown(
    windowController target: WindowController?, jobRunner: JobRunner?
  ) -> [Task<Void, Never>] {
    let jobs = MainActor.assumeIsolated { jobRunner?.beginShutdown() }
    let harnesses = target.flatMap {
      $0.needsDeferredHarnessShutdown ? $0.beginShutdownAllHarnesses() : nil
    }
    return [jobs, harnesses].compactMap { $0 }
  }

  @MainActor
  private func completeDeferredTermination() {
    guard terminationState == .shuttingDown else { return }
    terminationState = .readyToTerminate
    replyToShouldTerminate(true)
  }

  private func confirmQuitIfNeeded(
    windowController target: WindowController?, jobRunner: JobRunner?
  ) -> Bool {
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
    let busyKinds = HarnessCloseGate.busyKinds(
      hasTerminal: hasTerminalProcessForQuit(),
      harnessCount: target?.activeOrWaitingHarnessConversationCount() ?? 0,
      jobCount: MainActor.assumeIsolated { jobRunner?.runsToConfirm(in: nil) } ?? 0)
    return busyKinds.isEmpty || confirmBusy(busyKinds, language)
  }

  func applicationWillTerminate(_ notification: Notification) {
    ControlServer.shared.stop()
    windowController?.settleSettingsPaletteEditing()
    MainActor.assumeIsolated { windowController?.finalizeHarnessForTermination() }
    windowController?.flushSave()
    MainActor.assumeIsolated { jobRunner?.close() }
  }
}
