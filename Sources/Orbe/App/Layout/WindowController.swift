import AppKit
import GhosttyKit
import SwiftUI

final class WindowController: NSObject, NSWindowDelegate {
  let window: OrbeWindow
  let statusModel: StatusRowModel
  let model: AppShellModel
  private let hostingView: ChromeHostingView
  let session: SessionController
  var groupFaces: [ObjectIdentifier: GroupFaces] = [:]
  // tab を持つのは、面がある間に ObjectIdentifier が別のタブに使い回されないようにするため。
  var tabFaces: [ObjectIdentifier: (tab: WorkspaceTab, face: GroupFacesView.TabFace)] = [:]
  let harnessResumeConnector: HarnessResumeConnector?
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
  var onLanguageChanged: (() -> Void)?
  var whenJobsReady: (@escaping () -> Void) -> Void = { $0() }
  var jobsToConfirm: ((UUID) -> HarnessCloseGate.WorkspaceJobs)?
  var jobConversations: ((_ run: UUID) throws -> [StepConversation])?
  var jobWaitNotices: (() -> [JobNotice])?
  var triggerProblemNotices: (() -> [JobNotice])?
  var foldersUsedByJobs: (() -> [String])?
  let missedJobNotices = MissedJobNotices()
  var pendingConfigReload: DispatchWorkItem?
  var isApplyingRestoredSize = false
  var editorShownTab: WorkspaceTab? { store.screen.showsEditor ? activeTab : nil }
  var renderedEditorTab: WorkspaceTab? {
    didSet {
      if renderedEditorTab !== oldValue { optionHold.interrupt() }
    }
  }
  let optionHold: OptionHoldMonitor
  var windowPin = WindowPinState()
  var pinAuraController: WindowPinAuraController?
  private var chromeDirty = false
  private var chromeFlushScheduled = false
  let updaterService = UpdaterService()
  let attentionStore = AttentionStore()
  let soundPlayer: AgentSoundPlaying
  let presentsUI: Bool
  private(set) lazy var editorSurfaces = EditorSurfaces(
    registry: MainActor.assumeIsolated { AppSyntaxRegistry.current() },
    language: { [weak self] in self?.localization.language ?? .systemDefault },
    rendered: MainActor.assumeIsolated { RenderedView(root: BundledResources.root) })

  var store: SessionStore { session.store }
  var workspaces: [Workspace] { session.workspaces }
  var activeWorkspace: Int { session.activeWorkspace }
  var current: Workspace { session.current }
  var activeTab: WorkspaceTab? { session.activeTab }
  var terminals: any TabTerminals { session.terminals }
  var settingsStore: SettingsStore { session.settingsStore }
  var agentLauncher: AgentLauncher { session.agentLauncher }
  var harnessRuntime: HarnessRuntime { session.harnessRuntime }
  var sessionLog: AgentSessionLog { session.sessionLog }
  var localization: LocalizationStore { session.localization }
  var presentedOverlay: AppShellModel.Overlay { model.overlay }

  init(
    window: OrbeWindow = OrbeWindow(), harnessResumeConnector: HarnessResumeConnector? = nil,
    terminals: any TabTerminals = TabTerminalsFactory.make(),
    soundPlayer: AgentSoundPlaying = AgentSoundOutput.make(), presentsUI: Bool = true
  ) {
    self.window = window
    self.harnessResumeConnector = harnessResumeConnector
    self.soundPlayer = soundPlayer
    self.presentsUI = presentsUI
    session = SessionController(terminals: terminals)
    let statusModel = StatusRowModel()
    self.statusModel = statusModel
    let model = AppShellModel(statusModel: statusModel, content: NSView())
    self.model = model
    hostingView = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: chromeTranslucency, agentIconResolver: agentIconResolver,
        fontResolver: fontResolver, localization: session.localization))
    optionHold = OptionHoldMonitor(window: window)
    super.init()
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
    if let file = session.savedFile.take() {
      restore(from: file)
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      store.load(workspaces: [Workspace(name: "default", rootPath: home)], activeWorkspace: 0)
      newTab()
      applyActiveWorkspaceConfig()
    }
    ensureHome()
    agentLauncher.onDetect = { [weak self] in self?.agentDetectionDidFinish($0) }
    agentLauncher.syncAgentPluginOnLaunch()
    showFirstRunFlow()
    cleanupLegacyCompletionIfNeeded()
    wireUpdateUI()
    window.center()
  }

  deinit {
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
      guard let self, !event.modifierFlags.contains(.command) else { return }
      activeTab.flatMap(surfaceView(of:))?.clearHoveredLink()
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

  func tabsDidReorder() {
    endTabRenameIfDetached()
    refreshChrome()
    session.scheduleSave()
  }

  func newTab() {
    openTab(workspaceIndex: activeWorkspace, cwd: nil)
  }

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
  }

  func windowDidBecomeKey(_ notification: Notification) {
    consumeVisibleTabDone()
    visibleTab.flatMap(harnessHost(of:))?.streamModel?.refreshWorkingLocation()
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
