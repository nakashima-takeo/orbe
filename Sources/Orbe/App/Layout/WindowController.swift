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
  var isReopenedNoticePending = false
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
  var foldersUsedByJobs: (() -> [String])?
  var pendingConfigReload: DispatchWorkItem?
  var isApplyingRestoredSize = false
  var editorShownTab: WorkspaceTab? { store.screen.showsEditor ? activeTab : nil }
  var renderedEditorTab: WorkspaceTab? {
    didSet {
      guard renderedEditorTab !== oldValue else { return }
      optionHold.interrupt()
      reportVisibility()
    }
  }
  let optionHold: OptionHoldMonitor
  let userOperationMonitor: UserOperationMonitor
  var windowPin = WindowPinState()
  var pinAuraController: WindowPinAuraController?
  private var chromeDirty = false
  private var chromeFlushScheduled = false
  let updaterService = UpdaterService()
  var loginItem: LoginItem?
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
  var attentionStore: AttentionStore { session.attention.list }
  var soundPlayer: AgentSoundPlaying { session.attention.soundPlayer }
  var visibleTab: WorkspaceTab? { session.attention.visibleTab }
  var presentedOverlay: AppShellModel.Overlay { model.overlay }

  convenience init(
    window: OrbeWindow = OrbeWindow(), harnessResumeConnector: HarnessResumeConnector? = nil,
    terminals: any TabTerminals = TabTerminalsFactory.make(),
    soundPlayer: AgentSoundPlaying = AgentSoundOutput.make(), presentsUI: Bool = true
  ) {
    self.init(
      session: SessionController(terminals: terminals, soundPlayer: soundPlayer), window: window,
      harnessResumeConnector: harnessResumeConnector, presentsUI: presentsUI)
  }

  init(
    session: SessionController, window: OrbeWindow = OrbeWindow(),
    harnessResumeConnector: HarnessResumeConnector? = nil, presentsUI: Bool
  ) {
    self.session = session
    self.window = window
    self.harnessResumeConnector = harnessResumeConnector
    self.presentsUI = presentsUI
    let statusModel = StatusRowModel()
    self.statusModel = statusModel
    let model = AppShellModel(statusModel: statusModel, content: NSView())
    self.model = model
    hostingView = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: chromeTranslucency, agentIconResolver: agentIconResolver,
        fontResolver: fontResolver, localization: session.localization))
    optionHold = OptionHoldMonitor(window: window)
    userOperationMonitor = UserOperationMonitor(window: window)
    super.init()
    wireComponents()
    reportVisibility()

    let restoredSize = store.screen.windowSize
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isRestorable = false
    window.delegate = self
    window.contentView = hostingView
    syncWindowOpacity()
    hostingView.layoutSubtreeIfNeeded()
    wireChromeCallbacks()

    restoreWindowSize(restoredSize)
    session.start()
    showFirstRunFlow()
    cleanupLegacyCompletionIfNeeded()
    wireUpdateUI()
    window.center()
  }

  deinit {
    MainActor.assumeIsolated { finalizeHarnessForTermination() }
  }

  private func wireChromeCallbacks() {
    statusModel.onSelect = { [weak self] i in self?.session.select(i) }
    statusModel.onSelectHome = { [weak self] in
      guard let self, let home = store.home else { return }
      session.select(.tab(home.tab))
    }
    statusModel.onCloseTab = { [weak self] i in
      guard let self, self.current.tabs.indices.contains(i) else { return }
      self.closeTab(self.current.tabs[i])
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
      self?.session.moveTab(from: from, to: to)
    }
    statusModel.onReorderSegment = { [weak self] from, to in
      self?.session.moveSegment(containing: from, to: to)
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
    userOperationMonitor.onOperation = { [weak self] in
      self?.reportVisibility()
      self?.session.attention.userOperated()
    }
    wireHarnessWindowEvents()
    wireHarnessRuntime()
    wireSession()
  }

  private func wireOptionHold() {
    optionHold.windowAllows = { [weak self] in self?.allowsPeek ?? false }
    optionHold.onChange = { [weak self] in self?.optionHoldDidChange() }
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
    refreshClosedAgentsPalette()
    refreshTabAddMenuClosedAgents()
    refreshWorkspacePaletteLiveStates()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    reportVisibility()
    visibleTab.flatMap(harnessHost(of:))?.streamModel?.refreshWorkingLocation()
    refreshShownHomeDraft()
    syncActiveHarnessFocus(firstResponder: window.firstResponder)
    syncExposedHarnessConfirmGuard()
    refreshChrome()
    syncWindowBlur()
    syncWindowPinPresentation()
    showPendingReopenedNotice()
  }

  func windowDidResignKey(_ notification: Notification) {
    optionHold.cancel()
    reportVisibility()
    syncActiveHarnessFocus(firstResponder: nil)
    syncExposedHarnessConfirmGuard()
  }
}
