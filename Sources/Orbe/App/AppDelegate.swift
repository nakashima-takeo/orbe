import AppKit
import OrbeEditorCore

enum QuitReason {
  case quit
  case update
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  enum TerminationState: Equatable {
    case idle
    case confirming
    case shuttingDown
    case readyToTerminate
  }

  private enum LaunchStage {
    case undecided
    case waitingToHide
  }

  private let launchMode: AppLaunchMode
  var windowController: WindowController!
  private var menuBarController: MenuBarController?
  private var jobRunner: JobRunner?
  private var pushSender: PushSender?
  private var localCmdTap: CmdDoubleTapMonitor?
  private var globalCmdTap: CmdDoubleTapMonitor?
  private var launchOrigin: LaunchOrigin?
  private var launchStage: LaunchStage?
  private var appObservations: [NSObjectProtocol] = []
  private(set) var terminationState: TerminationState = .idle
  private var isUpdateQuitScheduled = false
  private var onUpdateQuitDecision: ((Bool) -> Void)?

  var confirmUnsaved: ([EditorDocument], Language) -> Bool = { unsaved, language in
    MainActor.assumeIsolated {
      let response = UnsavedGate.alert(count: unsaved.count, language: language).runAppModal()
      return UnsavedGate.proceed(response, discarding: unsaved)
    }
  }

  var confirmBusy: ([HarnessCloseGate.BusyKind], Language) -> Bool = { kinds, language in
    MainActor.assumeIsolated {
      HarnessCloseGate.shouldProceed(
        HarnessCloseGate.quitAlert(kinds, language: language).runAppModal())
    }
  }

  var isShowingAppModal: () -> Bool = { NSApp.modalWindow != nil }

  var shutdownLimit: TimeInterval = 10

  var hideApp: () -> Void = { NSApp.hide(nil) }

  var canHandOverFront: () -> Bool = {
    FrontHandover.isPossible(
      from: NSWorkspace.shared.frontmostApplication, among: NSWorkspace.shared.runningApplications)
  }

  var observeApps: (@escaping () -> Void) -> [NSObjectProtocol] = FrontHandover.observe

  var isGlobalMonitoringPermitted: () -> Bool = { CmdDoubleTapMonitor.globalMonitoringPermitted }

  var terminateApp: () -> Void = { NSApp.terminate(nil) }

  var replyToShouldTerminate: (Bool) -> Void = { shouldTerminate in
    NSApp.reply(toApplicationShouldTerminate: shouldTerminate)
  }

  init(launchMode: AppLaunchMode = .current) {
    self.launchMode = launchMode
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    ControlServer.shared.prepareSocket()
    windowController = WindowController(
      session: SessionController(soundPlayer: launchMode.makeSoundPlayer()),
      presentsUI: launchMode.presentsUI)
    ControlServer.shared.onQuitForUpdate = { [weak self] in self?.quitForUpdate(onDecision: $0) }
    MainActor.assumeIsolated { startJobRunner() }
    windowController.onLanguageChanged = { [weak self] in self?.installMainMenu() }
    installMainMenu()
    windowController.loginItem = SystemLoginItemBackend().map { LoginItem(backend: $0) }
    MainActor.assumeIsolated { openToDevices() }
    startScreen()
    if launchMode.presentsUI {
      menuBarController = MenuBarController(
        store: windowController.attentionStore, windowController: windowController,
        localization: windowController.localization,
        quitAll: { [weak self] in self?.terminateApp() })
      syncGlobalCmdTapMonitor()
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }
    windowController.session.whenListed { [weak self] in self?.startOutsideWork() }
    localCmdTap = CmdDoubleTapMonitor(scope: .local) { [weak self] in
      guard let self else { return }
      if let menuBar = self.menuBarController, menuBar.isDropdownOpen {
        menuBar.closeDropdown()
        return
      }
      self.toggleAttentionPalette()
    }
    windowController.pruneUnusedHarnessAdaptersOnLaunch()
    windowController.startHarnessPluginMaintenance()
  }

  func launched(by origin: LaunchOrigin) {
    launchOrigin = origin
    decideScreen()
  }

  func startScreen() {
    switch launchMode {
    case .interactive: launchStage = .undecided
    case .screenClosed: startClosed()
    case .backgroundOnly: break
    }
    decideScreen()
    windowController.loginItem?.prepareAtLaunch { [weak self] in self?.decideScreen() }
  }

  private func decideScreen() {
    guard launchStage == .undecided,
      let opens = launchOrigin?.opensScreen(with: windowController.loginItem)
    else { return }
    launchStage = nil
    guard !windowController.window.hasBeenOpened else { return }
    if opens { windowController.window.bringToFront() } else { startClosed() }
  }

  private func startClosed() {
    launchStage = .waitingToHide
    appObservations = observeApps { [weak self] in self?.hideIfPossible() }
    hideIfPossible()
  }

  // 前面を渡せるアプリが無いときに隠すと、macOS は元へ戻して前面にすることがある。
  private func hideIfPossible() {
    guard launchStage == .waitingToHide, !windowController.window.hasBeenOpened, canHandOverFront()
    else { return }
    launchStage = nil
    hideApp()
  }

  @MainActor
  func startJobRunner() {
    let session = windowController.session
    let runner = JobRunner(
      extensionCatalog: { [weak session] in session?.harnessRuntimeCatalog(workspaceId: $0) },
      workspaceFolder: { [weak session] id in
        session?.workspaces.first { $0.id == id }?.rootPath
      },
      windowUsage: { [weak windowController, weak session] in
        windowController?.windowUsage() ?? session?.tabUsage() ?? WorktreeUsage()
      }, harness: JobConversations(session.harnessRuntime))
    runner.isAwaitingTabs = true
    jobRunner = runner
    ControlServer.shared.jobs = runner
    session.connectJobs(runner)
    session.attention.connect(runner)
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    guard launchMode.presentsUI else { return }
    syncGlobalCmdTapMonitor()
    remindOfJobs(isFrontmost: true)
    windowController?.model.settingsPalette?.loginItem?.refresh()
  }

  @objc private func didWake() { remindOfJobs(isFrontmost: false) }

  private func remindOfJobs(isFrontmost: Bool) {
    DispatchQueue.main.async { [weak self] in
      self?.windowController?.remindOfJobs(isFrontmost: isFrontmost)
    }
  }

  func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows: Bool
  ) -> Bool {
    guard launchMode.presentsUI else { return false }
    windowController?.window.bringToFront()
    return true
  }

  func applicationDidUnhide(_ notification: Notification) {
    guard launchMode.presentsUI, let windowController else { return }
    let window = windowController.window
    if launchStage == nil || window.hasBeenOpened, !window.isVisible { window.bringToFront() }
    windowController.showPendingReopenedNotice()
  }

  func applicationDidResignActive(_ notification: Notification) {
    windowController?.keepAppModalAbovePinnedWindow()
  }

  private func syncGlobalCmdTapMonitor() {
    let granted = isGlobalMonitoringPermitted()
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

  func toggleAttentionPalette() {
    guard windowController.window.isOpen else {
      windowController.window.bringToFront()
      windowController.showAttentionPalette()
      return
    }
    windowController.toggleAttentionPalette()
  }

  @objc func checkForUpdates(_ sender: Any?) {
    guard let windowController else { return }
    if !windowController.window.isOpen { windowController.window.bringToFront() }
    windowController.showUpdateCheck()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func quitForUpdate(onDecision: @escaping (Bool) -> Void) {
    guard terminationState == .idle, !isUpdateQuitScheduled else { return onDecision(false) }
    isUpdateQuitScheduled = true
    // main の DispatchQueue の処理の中で終了を呼ぶと、終わるまで、main に積んだ処理が進まない。
    // アプリモーダルの間は default の処理が進まないので、その間も処理して断る。
    RunLoop.main.perform(inModes: [.default, .modalPanel]) { [self] in
      isUpdateQuitScheduled = false
      guard terminationState == .idle, !isShowingAppModal() else { return onDecision(false) }
      onUpdateQuitDecision = onDecision
      terminateApp()
      reportUpdateQuitDecision(false)
    }
  }

  private func reportUpdateQuitDecision(_ proceeds: Bool) {
    onUpdateQuitDecision?(proceeds)
    onUpdateQuitDecision = nil
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let isForUpdate = onUpdateQuitDecision != nil || UpdateQuitEvent.isCurrent
    return handleShouldTerminate(
      for: isForUpdate ? .update : .quit, windowController: windowController, jobRunner: jobRunner)
  }

  func handleShouldTerminate(
    for reason: QuitReason, windowController target: WindowController?, jobRunner: JobRunner?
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
      guard confirmQuitIfNeeded(for: reason, windowController: target, jobRunner: jobRunner) else {
        terminationState = .idle
        return .terminateCancel
      }
      reportUpdateQuitDecision(true)
      stopOutsideWork()
      target?.session.beginTerminationGuard()
      let stops = beginShutdown(for: reason, windowController: target, jobRunner: jobRunner)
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
    for reason: QuitReason, windowController target: WindowController?, jobRunner: JobRunner?
  ) -> [Task<Void, Never>] {
    let jobs = MainActor.assumeIsolated { jobRunner?.beginShutdown() }
    let harnesses = (target?.session).flatMap {
      $0.needsDeferredHarnessShutdown ? $0.beginShutdownAllHarnesses() : nil
    }
    let worktreeStarts = MainActor.assumeIsolated { target?.session.cancelWorktreeStarts() }
    let terminals = (target?.terminals).map { terminals in
      Task { @MainActor in
        switch reason {
        case .quit: await terminals.stopAll()
        case .update: await terminals.leaveAll()
        }
      }
    }
    return [jobs, harnesses, worktreeStarts, terminals].compactMap { $0 }
  }

  @MainActor
  private func completeDeferredTermination() {
    guard terminationState == .shuttingDown else { return }
    terminationState = .readyToTerminate
    replyToShouldTerminate(true)
  }

  private func confirmQuitIfNeeded(
    for reason: QuitReason, windowController target: WindowController?, jobRunner: JobRunner?
  ) -> Bool {
    guard launchMode.presentsUI else { return true }
    let language = target?.localization.language ?? .systemDefault
    if let unsaved = target?.unsavedDocuments(), !unsaved.isEmpty {
      target?.window.bringToFront()
      guard confirmUnsaved(unsaved, language) else { return false }
    }
    let busyKinds = HarnessCloseGate.busyKinds(
      hasTerminal: reason == .quit && target?.terminals.needsConfirmQuit == true,
      harnessCount: target?.activeOrWaitingHarnessConversationCount() ?? 0,
      jobCount: MainActor.assumeIsolated { jobRunner?.runsToConfirm(in: nil) } ?? 0)
    guard !busyKinds.isEmpty else { return true }
    target?.window.bringToFront()
    return confirmBusy(busyKinds, language)
  }

  func applicationWillTerminate(_ notification: Notification) {
    stopOutsideWork()
    windowController?.settleSettingsPaletteEditing()
    MainActor.assumeIsolated { windowController?.session.finalizeHarnessForTermination() }
    windowController?.session.flushSave()
    MainActor.assumeIsolated { jobRunner?.close() }
  }
}

extension AppDelegate {
  @MainActor
  private func openToDevices() {
    guard let access = RemoteAccess.forThisMac(), let keys = PushKeyStore.forThisMac() else {
      return
    }
    windowController.remoteAccess = access
    windowController.pushKeys = keys
    windowController.session.connect(access)
    pushSender = PushSender(session: windowController.session, access: access, keys: keys)
    let notifications = NSWorkspace.shared.notificationCenter
    notifications.addObserver(
      self, selector: #selector(willSleepRemoteAccess), name: NSWorkspace.willSleepNotification,
      object: nil)
    notifications.addObserver(
      self, selector: #selector(didWakeRemoteAccess), name: NSWorkspace.didWakeNotification,
      object: nil)
  }

  @objc private func willSleepRemoteAccess() {
    MainActor.assumeIsolated { windowController.remoteAccess?.willSleep() }
  }

  @objc private func didWakeRemoteAccess() {
    MainActor.assumeIsolated { windowController.remoteAccess?.didWake() }
  }

  private func startOutsideWork() {
    ControlServer.shared.start(
      target: windowController.session, screen: windowController)
    MainActor.assumeIsolated {
      windowController.remoteAccess?.start()
      pushSender?.start()
      jobRunner?.isAwaitingTabs = false
    }
  }

  // ControlServer.stop() は、外からの受け口を閉じない。残すと、終了の処理の間もデバイスがつなぎ直せる。
  private func stopOutsideWork() {
    MainActor.assumeIsolated {
      pushSender?.stop()
      windowController?.remoteAccess?.stop()
    }
    ControlServer.shared.stop()
  }
}
