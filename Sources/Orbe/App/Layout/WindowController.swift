import AppKit
import GhosttyKit
import SwiftUI

final class WindowController: NSObject, NSWindowDelegate {
  let window: OrbeWindow
  let statusModel: StatusRowModel
  let model: AppShellModel
  private let hostingView: ChromeHostingView
  let store: SessionStore
  let tabIds: TabIdSequence
  let harnessRuntime: HarnessRuntime
  let harnessResumeConnector: HarnessResumeConnector?
  let terminals: any TabTerminals
  var onFirstListed: (() -> Void)?
  var closedBeforeConnecting: Set<Int> = []
  var isShowingReopenedNotice = false
  weak var pendingAdapterRetryTab: WorkspaceTab?
  weak var lastExposedHarnessTab: WorkspaceTab?
  weak var shownHomeStream: HarnessStreamModel?
  let homeTips = HomeTipRotation()
  var isConfirmingClose = false
  let chromeTranslucency = ChromeTranslucency()
  let agentIconResolver = AgentIconResolver()
  let fontResolver = ChromeFontResolver()
  let editorSidebar = MainActor.assumeIsolated { EditorSidebarState.loaded() }
  let harnessTextZoom = MainActor.assumeIsolated { HarnessTextZoom.loaded() }
  let localization = LocalizationStore(
    language: Language(rawValue: AppStatePersistence.load()?.preferredLanguage ?? "")
      ?? .systemDefault)
  var onLanguageChanged: (() -> Void)?
  var onWorkspaceRemoved: ((UUID) -> Void)?
  var onWorkspaceDirChanged: (() -> Void)?
  var whenJobsReady: (@escaping () -> Void) -> Void = { $0() }
  var jobsToConfirm: ((UUID) -> HarnessCloseGate.WorkspaceJobs)?
  var jobConversations: ((_ run: UUID) throws -> [StepConversation])?
  lazy var isUsedByJobRun: (_ conversation: UUID) -> Bool = { [harnessRuntime] conversation in
    MainActor.assumeIsolated { harnessRuntime.conversationStore.isJobConversation(conversation) }
  }
  var jobWaitNotices: (() -> [JobNotice])?
  var triggerProblemNotices: (() -> [JobNotice])?
  var foldersUsedByJobs: (() -> [String])?
  let missedJobNotices = MissedJobNotices()
  let saveDelay = MainActor.assumeIsolated { EditorDelay() }
  var pendingConfigReload: DispatchWorkItem?
  var rememberedWindowSize: WindowSize?
  var isApplyingRestoredSize = false
  var editorShownTab: WorkspaceTab? {
    didSet {
      if editorShownTab !== oldValue { optionHold.interrupt() }
    }
  }
  let optionHold: OptionHoldMonitor
  var windowPin = WindowPinState()
  var pinAuraController: WindowPinAuraController?
  private var chromeDirty = false
  private var chromeFlushScheduled = false
  var lastEmittedTitles: [Int: String] = [:]
  private(set) var sessionTitleTracker: AgentSessionTitleTracker?
  let settingsStore = SettingsStore()
  let agentLauncher = AgentLauncher()
  let updaterService = UpdaterService()
  let attentionStore = AttentionStore()
  let soundPlayer: AgentSoundPlaying
  let presentsUI: Bool
  let sessionLog = AgentSessionLog()
  private(set) lazy var editorSurfaces = EditorSurfaces(
    registry: MainActor.assumeIsolated { AppSyntaxRegistry.current() },
    language: { [weak self] in self?.localization.language ?? .systemDefault },
    rendered: MainActor.assumeIsolated { RenderedView(root: BundledResources.root) })

  var workspaces: [Workspace] { store.workspaces }
  var activeWorkspace: Int { store.activeWorkspace }
  var current: Workspace { store.current }
  var presentedOverlay: AppShellModel.Overlay { model.overlay }

  init(
    window: OrbeWindow = OrbeWindow(), harnessResumeConnector: HarnessResumeConnector? = nil,
    terminals: any TabTerminals = TabTerminalsFactory.make(),
    soundPlayer: AgentSoundPlaying = AgentSoundOutput.make(), presentsUI: Bool = true
  ) {
    self.window = window
    self.harnessResumeConnector = harnessResumeConnector
    self.terminals = terminals
    self.soundPlayer = soundPlayer
    self.presentsUI = presentsUI
    let persistedOutcome = WorkspacePersistence.loadOutcome()
    tabIds = TabIdSequence(
      file: WorkspacePersistence.fileURL?.deletingLastPathComponent()
        .appendingPathComponent("tab-ids.json"),
      continuing: persistedOutcome.file)
    harnessRuntime = MainActor.assumeIsolated { HarnessRuntime.open(for: persistedOutcome) }
    let statusModel = StatusRowModel()
    self.statusModel = statusModel
    let model = AppShellModel(statusModel: statusModel, content: NSView())
    self.model = model
    hostingView = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: chromeTranslucency, agentIconResolver: agentIconResolver,
        fontResolver: fontResolver, localization: localization))
    store = SessionStore()
    optionHold = OptionHoldMonitor(window: window)
    super.init()
    sessionTitleTracker = makeSessionTitleTracker()
    wireComponents()

    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isRestorable = false
    window.delegate = self
    window.contentView = hostingView
    syncWindowOpacity()
    hostingView.layoutSubtreeIfNeeded()
    wireChromeCallbacks()

    HomeFolder.ensureDirectory()
    if let file = persistedOutcome.file {
      restore(from: file)
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      store.load(workspaces: [Workspace(name: "default", rootPath: home)], activeWorkspace: 0)
      newTab()
      applyActiveWorkspaceConfig()
    }
    ensureHome()
    agentLauncher.appModel = model
    agentLauncher.localization = localization
    configureAgentDefaults()
    agentLauncher.onLaunch = { [weak self] option, env in self?.launchGUIAgent(option, env: env) }
    agentLauncher.onDetect = { [weak self] commands in
      MainActor.assumeIsolated {
        self?.harnessRuntime.installMissingAdapters(
          forDetected: Set(commands.compactMap(HarnessAgentKind.init(rawValue:))))
      }
    }
    agentLauncher.onDismissPalette = { [weak self] in
      self?.focusSelection()
      self?.reconfirmFocusNextTick()
    }
    agentLauncher.syncAgentPluginOnLaunch()
    showFirstRunFlow()
    cleanupLegacyCompletionIfNeeded()
    wireUpdateUI()
    window.center()
  }

  deinit {
    sessionTitleTracker?.stop()
    MainActor.assumeIsolated { finalizeHarnessForTermination() }
  }

  private func wireChromeCallbacks() {
    statusModel.onSelect = { [weak self] i in self?.select(i) }
    statusModel.onSelectHome = { [weak self] in
      guard let self, let home = store.home else { return }
      select(.tab(home.tab))
    }
    statusModel.onCloseTab = { [weak self] i in
      guard let self, self.current.tabs.indices.contains(i) else { return }
      self.closeTab(self.current.tabs[i], origin: .gesture)
    }
    statusModel.onResetAgentState = { [weak self] id in
      guard let self, let tab = self.current.tabs.first(where: { $0.id == id }) else { return }
      tab.resetAgentState()
      self.refreshChrome()
    }
    statusModel.onOpenTabAddMenu = { [weak self] in self?.showTabAddMenu() }
    statusModel.onOpenWorktreePalette = { [weak self] in self?.showWorktreePalette() }
    statusModel.onAttentionTap = { [weak self] in self?.showAttentionPalette() }
    statusModel.onOpenSettings = { [weak self] in self?.showSettingsPalette() }
    hostingView.onWindowCommand = { [weak self] in self?.handleWindowKeyCommand($0) ?? false }
    hostingView.onOverlayKeyEquivalent = { [weak self] in self?.handleOverlayKey($0) ?? false }
    statusModel.onReorder = { [weak self] from, to in
      guard let self, self.store.moveTab(from: from, to: to) else { return }
      self.tabsDidReorder()
    }
    statusModel.onReorderSegment = { [weak self] from, to in
      guard let self, self.store.moveSegment(containing: from, to: to) else { return }
      self.tabsDidReorder()
    }
    model.onOverlayChange = { [weak self] in self?.overlayDidChange() }
    window.keyViewBlockedSubtree = { [weak self] in
      guard let self, self.model.overlay != .none else { return nil }
      return self.model.content
    }
    window.onFlagsChanged = { [weak self] event in
      if !event.modifierFlags.contains(.command) {
        self?.activeTab?.terminalBody?.surfaceView?.clearHoveredLink()
      }
    }
  }

  private func wireComponents() {
    wireOptionHold()
    wireHarnessWindowEvents()
    wireHarnessRuntime()
    wireTerminals()
  }

  private func wireOptionHold() {
    optionHold.windowAllows = { [weak self] in self?.allowsPeek ?? false }
    optionHold.onChange = { [weak self] in self?.optionHoldDidChange() }
  }

  private func tabsDidReorder() {
    endTabRenameIfDetached()
    refreshChrome()
    scheduleSave()
  }

  func wire(_ tab: WorkspaceTab, in workspace: Workspace) -> WorkspaceTab {
    lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: workspace.rootPath)
    tab.onClose = { [weak self, weak tab] origin in self?.closeTab(tab, origin: origin) }
    tab.onTitleChange = { [weak self, weak tab, weak workspace] in
      self?.tabDidChangeTitle(tab, in: workspace)
    }
    tab.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    switch tab.body {
    case .terminal(let body):
      wireSessionTitle(of: body, in: tab)
      body.onPwdChange = { [weak self, weak tab, weak workspace] in
        self?.tabDidReportPwd(tab, in: workspace)
      }
      body.onAgentStateChange = { [weak self, weak tab] in
        guard let self, let tab else { return }
        keep(tab)
        consumeVisibleTabDone()
        refreshChrome()
      }
      body.onAgentNeedsAttention = { [weak self, weak tab] in
        guard let self, let tab, let notification = agentNotification(for: tab) else { return }
        deliver(notification)
      }
      body.onIdentityTransition = { [weak self, weak tab] transition, date in
        guard let self, let tab else { return }
        self.recordSessionEvent(transition, at: date, of: tab)
        self.scheduleSave()
      }
    case .harness(let body):
      wireHarnessBody(body, for: tab, in: workspace)
    }
    return tab
  }

  func newTab() {
    openTab(workspaceIndex: activeWorkspace, cwd: nil)
  }

  var activeTab: WorkspaceTab? { current.selectedTab }

  func refreshChrome() {
    window.title = current.name
    chromeDirty = true
    guard !chromeFlushScheduled else { return }
    chromeFlushScheduled = true
    DispatchQueue.main.async { [weak self] in self?.flushChrome() }
  }

  func flushChrome() {
    chromeFlushScheduled = false
    guard chromeDirty else { return }
    chromeDirty = false
    statusModel.update(
      StatusRowModel.Snapshot(
        workspace: current.name,
        home: store.isHome(activeWorkspace) ? current.name : nil,
        strip: tabStrip(of: current),
        selection: chromeSelection(of: current),
        location: chromeLocation,
        rollup: AgentRollup.ordered(AgentRollup.grandTotal(of: workspaces))))
    refreshAttentionSnapshot()
    refreshClosedAgentsPalette()
    refreshTabAddMenuClosedAgents()
    refreshWorkspacePaletteLiveStates()
    syncSessionTitles()
  }

  private func tabDidReportPwd(_ tab: WorkspaceTab?, in workspace: Workspace?) {
    guard let tab else { return }
    if let workspace { emitDisplayTitleIfNeeded(for: tab, in: workspace) }
    let key = GitWorktreeRoot.root(of: tab.cwd)
    guard key != tab.groupKey else {
      refreshChrome()
      scheduleSave()
      return
    }
    let old = tab.group
    let restoreSearchFocus = tab.terminalBody?.surfaceView?.searchBar?.fieldFocusRestorer()
    moveToGroup(tab, key: key)
    let reordered = store.regroup(tab) == activeWorkspace
    reconcileContent()
    if tab.group !== old, tab === activeTab { (restoreSearchFocus ?? focusSelection)() }
    if reordered {
      tabsDidReorder()
    } else {
      refreshChrome()
      scheduleSave()
    }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    consumeVisibleTabDone()
    visibleTab?.refreshHarnessWorkingLocation()
    refreshShownHomeDraft()
    syncActiveHarnessFocus(firstResponder: window.firstResponder)
    syncExposedHarnessConfirmGuard()
    refreshChrome()
    syncWindowBlur()
    syncWindowPinPresentation()
  }

  func windowDidResignKey(_ notification: Notification) {
    optionHold.cancel()
    syncActiveHarnessFocus(firstResponder: nil)
    syncExposedHarnessConfirmGuard()
  }
}
