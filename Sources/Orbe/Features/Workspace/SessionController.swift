import Foundation

final class SessionController {
  let store = SessionStore()
  let tabIds: TabIdSequence
  let terminals: any TabTerminals
  let harnessRuntime: HarnessRuntime
  let settingsStore = SettingsStore()
  let agentLauncher = AgentLauncher()
  let sessionLog = AgentSessionLog()
  let lastExchanges = LastExchangeStore()
  let queuedInstructions = QueuedInstructionStore()
  private(set) lazy var sessionTitleTracker = makeSessionTitleTracker()
  private(set) lazy var closedAgentRecords = makeClosedAgentRecords()
  var lastEmittedTitles: [Int: String] = [:]
  let localization = LocalizationStore(
    language: Language(rawValue: AppStatePersistence.load()?.preferredLanguage ?? "")
      ?? .systemDefault)
  let attention: AttentionController
  let saveDelay = MainActor.assumeIsolated { EditorDelay() }
  let harnessResumeConnector: HarnessResumeConnector?
  weak var pendingAdapterRetryTab: WorkspaceTab?
  private var savedFile: WorkspacesFile?
  var closedBeforeConnecting: Set<Int> = []
  var onChange: ((SessionChange) -> Void)?
  var onAttentionUpdated: (() -> Void)?
  var onFirstListed: (() -> Void)?
  var conversationStartWaits: [UUID: ConversationStartWait] = [:]
  var unconfirmedStarts: [Int: () -> Void] = [:]
  var worktreeStarts: [UUID: WorktreeStart] = [:]
  var onWorkspaceRemoved: ((UUID) -> Void)?
  var onWorkspaceDirChanged: (() -> Void)?
  var whenJobsReady: (@escaping () -> Void) -> Void = { $0() }
  var jobsToConfirm: ((UUID) -> HarnessCloseGate.WorkspaceJobs)?
  var jobConversations: ((_ run: UUID) throws -> [StepConversation])?
  var foldersUsedByJobs: (() -> [String])?
  var conversationsHeldByJobs: (() -> [ConversationHeldByJob])?
  var requestEndings = RequestEndings()
  var requestHooks: [String: WaitingRequestHook] = [:]
  var acceptsDeviceAnswers: () -> Bool = { false }
  let terminalWaits: TerminalWaits
  let clock: TimerClock
  let gitHub: GitHubCLI
  let openLists: GitHubOpenLists
  var losesUnsavedDocuments: (_ closing: WorkspaceTab) -> Bool = { _ in false }
  lazy var isUsedByJobRun: (_ conversation: UUID) -> Bool = { [harnessRuntime] conversation in
    MainActor.assumeIsolated { harnessRuntime.conversationStore.isJobConversation(conversation) }
  }

  var workspaces: [Workspace] { store.workspaces }
  var activeWorkspace: Int { store.activeWorkspace }
  var current: Workspace { store.current }
  var activeTab: WorkspaceTab? { store.screen.selectedTab(in: current) }

  var isTerminatingHarness: Bool {
    MainActor.assumeIsolated { harnessRuntime.isTerminating }
  }

  init(
    terminals: any TabTerminals = TabTerminalsFactory.make(),
    soundPlayer: AgentSoundPlaying = AgentSoundOutput.make(),
    presence: UserPresence = .make(),
    harnessResumeConnector: HarnessResumeConnector? = nil,
    clock: TimerClock = .uptime,
    gitHub: GitHubCLI = .shared,
    openLists: GitHubOpenLists = .shared
  ) {
    self.terminals = terminals
    self.harnessResumeConnector = harnessResumeConnector
    self.clock = clock
    self.gitHub = gitHub
    self.openLists = openLists
    terminalWaits = TerminalWaits(clock: clock)
    attention = AttentionController(
      store: store, settings: settingsStore, localization: localization, soundPlayer: soundPlayer,
      presence: presence)
    let saved = WorkspacePersistence.loadOutcome()
    tabIds = TabIdSequence(
      file: WorkspacePersistence.fileURL?.deletingLastPathComponent()
        .appendingPathComponent("tab-ids.json"),
      continuing: saved.file)
    harnessRuntime = MainActor.assumeIsolated { HarnessRuntime.open(for: saved) }
    savedFile = saved.file
    if let size = saved.file?.windowSize { store.setWindowSize(size) }
    attention.onUpdate = { [weak self] in
      self?.showHeldRequestsInWatchedTab()
      // 一覧の更新が次の更新を呼ばないよう、attention には返さない。
      self?.onChange?(.attentionUpdated)
      self?.onAttentionUpdated?()
    }
    attention.onJobsChanged = { [weak self] in self?.onChange?(.jobsChanged) }
    queuedInstructions.onChange = { [weak self] in self?.notify(.chromeChanged) }
    terminalWaits.onSettle = { [weak self] in
      ControlServer.shared.remoteStateDidChange()
      self?.attention.setNeedsRefresh()
    }
    wireTerminals()
    wireHarnessRuntime()
  }

  deinit {
    MainActor.assumeIsolated { finalizeHarnessForTermination() }
  }

  func start() {
    HomeFolder.ensureDirectory()
    if let file = savedFile.take() {
      restore(from: file)
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      store.load(workspaces: [Workspace(name: "default", rootPath: home)], activeWorkspace: 0)
      newTab()
      notify(.activeWorkspaceChanged)
    }
    ensureHome()
    agentLauncher.syncAgentPluginOnLaunch()
    loadClosedAgentRecords()
  }

  func notify(_ change: SessionChange) {
    onChange?(change)
    attention.receive(change)
    settleConversationStarts(after: change)
    ControlServer.shared.remoteStateDidChange()
  }
}
