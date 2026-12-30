import Foundation

final class SessionController {
  let store = SessionStore()
  let tabIds: TabIdSequence
  let terminals: any TabTerminals
  let harnessRuntime: HarnessRuntime
  let settingsStore = SettingsStore()
  let agentLauncher = AgentLauncher()
  let sessionLog = AgentSessionLog()
  let localization = LocalizationStore(
    language: Language(rawValue: AppStatePersistence.load()?.preferredLanguage ?? "")
      ?? .systemDefault)
  let saveDelay = MainActor.assumeIsolated { EditorDelay() }
  let harnessResumeConnector: HarnessResumeConnector?
  weak var pendingAdapterRetryTab: WorkspaceTab?
  private var savedFile: WorkspacesFile?
  var closedBeforeConnecting: Set<Int> = []
  var onChange: ((SessionChange) -> Void)?
  var closeConversations: (([WorkspaceTab], Workspace, TabCloseOrigin) -> Void)?
  var onFirstListed: (() -> Void)?
  var onWorkspaceRemoved: ((UUID) -> Void)?
  var onWorkspaceDirChanged: (() -> Void)?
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
    harnessResumeConnector: HarnessResumeConnector? = nil
  ) {
    self.terminals = terminals
    self.harnessResumeConnector = harnessResumeConnector
    let saved = WorkspacePersistence.loadOutcome()
    tabIds = TabIdSequence(
      file: WorkspacePersistence.fileURL?.deletingLastPathComponent()
        .appendingPathComponent("tab-ids.json"),
      continuing: saved.file)
    harnessRuntime = MainActor.assumeIsolated { HarnessRuntime.open(for: saved) }
    savedFile = saved.file
    if let size = saved.file?.windowSize { store.setWindowSize(size) }
    wireTerminals()
    wireHarnessRuntime()
  }

  func start() {
    HomeFolder.ensureDirectory()
    if let file = savedFile.take() {
      restore(from: file)
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      store.load(workspaces: [Workspace(name: "default", rootPath: home)], activeWorkspace: 0)
      newTab()
      onChange?(.activeWorkspaceChanged)
    }
    ensureHome()
    agentLauncher.syncAgentPluginOnLaunch()
  }
}
