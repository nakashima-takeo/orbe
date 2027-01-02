import Foundation
import OrbeRemoteWire

@testable import Orbe

final class FakeControlTarget: ControlTarget, ControlScreen {

  var workspaces: [[String: Any]] = []
  var tabs: [[String: Any]] = []
  var agents: [[String: Any]] = []
  var remoteState = RemoteState(workspaces: [], tabs: [], requests: [])
  var onRemoteStateBuilt: (() -> Void)?
  private(set) var remoteStateCount = 0
  let spawnedTabId = 4242
  var startOptions = StartOptions(agents: [])
  var startSources = StartSources()
  private(set) var startSourcesRequests: [StartSourcesRequest] = []
  private(set) var startRequests: [StartConversationRequest] = []
  struct DismissedFailedStart: Equatable {
    let tabId: Int
    let stateChangedAt: RemoteTimestamp
  }
  var cancelledStarts: [UUID] = []
  var dismissedFailedStarts: [DismissedFailedStart] = []
  var startOutcome: @MainActor () async -> StartConversationReply = {
    StartConversationReply(outcome: .started, tabId: 4242)
  }
  var instructions: [SendInstructionRequest] = []
  var cancellations: [CancelInstructionRequest] = []
  var instructionOutcome: @MainActor () async -> SendInstructionReply = {
    SendInstructionReply(outcome: .sent)
  }
  var readMarks: [MarkReadRequest] = []
  private(set) var answers: [RemoteRequestAnswer] = []
  var activateResult: (activeWorkspaceId: UUID, tabIds: [Int])? = (
    activeWorkspaceId: FakeControlTarget.workspaceId, tabIds: []
  )
  static let workspaceId = UUID(uuidString: "0B5E4C3A-0000-4000-8000-000000000001")!
  var domainFailure: ControlError?

  func outcome(_ value: Any) -> Result<Any, ControlError> {
    if let failure = domainFailure { return .failure(failure) }
    return .success(value)
  }

  struct Spawn {
    let workspaceId: UUID?
    let cwd: String?
    let command: String?
    let selects: Bool
    let openedByJob: Bool
  }
  struct AgentSpawn {
    let command: String?
    let sessionId: String?
    let workspaceId: UUID?
    let cwd: String?
    let prompt: String?
    let openedByJob: Bool
  }
  struct Prompt {
    let tabId: Int
    let text: String
  }
  struct ConfigSet {
    let key: String
    let value: Any
    let scope: String
    let workspaceId: UUID?
  }
  struct CreatedWorkspace {
    let name: String
    let rootPath: String?
    let openedByJob: Bool
  }
  struct RestoredSessions {
    let sessionIds: [String]
    let openedByJob: Bool
  }
  struct RenamedWorkspace {
    let workspaceId: UUID
    let name: String
  }
  struct WorkspaceRoot {
    let workspaceId: UUID
    let rootPath: String
  }
  private(set) var spawns: [Spawn] = []
  private(set) var agentSpawns: [AgentSpawn] = []
  private(set) var prompts: [Prompt] = []
  private(set) var configSets: [ConfigSet] = []
  private(set) var configLists: [UUID?] = []
  private(set) var workspaceListCount = 0
  private(set) var tabLists: [UUID?] = []
  private(set) var agentLists: [UUID?] = []
  var customAgentLaunch: ((Int, String) -> AgentLaunch)?
  private(set) var createdWorkspaces: [CreatedWorkspace] = []
  private(set) var renamedWorkspaces: [RenamedWorkspace] = []
  private(set) var workspaceRoots: [WorkspaceRoot] = []
  private(set) var removedWorkspaceIds: [UUID] = []
  private(set) var activatedWorkspaceIds: [UUID] = []
  private(set) var focusedTabIds: [Int] = []
  private(set) var resolvedTabIds: [Int] = []
  private(set) var openedFiles: [(tabId: Int, path: String)] = []
  struct OpenedDiff {
    let tabId: Int
    let path: String
    let kind: EditorDiff.Kind
  }
  private(set) var openedDiffs: [OpenedDiff] = []
  private(set) var closedTabIds: [Int] = []
  private(set) var restoredSessions: [RestoredSessions] = []
  var harnessCalls: [FakeHarnessCall] = []

  let tab = {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.recordMaterializationStarted()
    return tab
  }()
  private var createdHarnessTab: WorkspaceTab?
  var harnessTab: WorkspaceTab {
    if let existing = createdHarnessTab { return existing }
    let created = WorkspaceTab.aloneHarness(cwd: "/tmp")
    createdHarnessTab = created
    return created
  }
  var tabId: Int { tab.id }
  var harnessTabId: Int { harnessTab.id }

  func controlResolveTab(_ id: Int) -> WorkspaceTab? {
    resolvedTabIds.append(id)
    if id == tab.id { return tab }
    if let createdHarnessTab, id == createdHarnessTab.id { return createdHarnessTab }
    return nil
  }

  func controlReadConversation(tabId: Int) -> Result<RemoteConversation, ControlError> {
    if let failure = domainFailure { return .failure(failure) }
    return .success(RemoteConversation(prompt: nil, response: nil))
  }

  func controlRequest(id: String) -> Result<RemoteRequestContent, ControlError> {
    if let failure = domainFailure { return .failure(failure) }
    return .success(RemoteRequestContent(requestId: id, questions: [], choices: []))
  }

  func controlAnswerRequest(
    _ answer: RemoteRequestAnswer, from deviceKey: Data
  ) -> Result<RemoteAnswerOutcome, ControlError> {
    answers.append(answer)
    return .success(.accepted)
  }

  func controlAwaitRequestAnswer(
    _ request: ClaudeRequest, id: String
  ) async -> WaitingRequestHook.Outcome { .released }

  func controlEndRequest(id: String) {}

  func controlShowRequest(id: String) {}

  func controlShowRequests(in tab: WorkspaceTab) -> ControlError? { nil }

  func controlListWorkspaces() -> [[String: Any]] {
    workspaceListCount += 1
    return workspaces
  }
  func controlListTabs(workspaceId: UUID?) -> Result<[[String: Any]], ControlError> {
    tabLists.append(workspaceId)
    if let failure = domainFailure { return .failure(failure) }
    return .success(tabs)
  }
  func controlListAgents(workspaceId: UUID?) -> Result<[[String: Any]], ControlError> {
    agentLists.append(workspaceId)
    if let failure = domainFailure { return .failure(failure) }
    return .success(agents)
  }

  func controlRemoteState() -> RemoteState {
    remoteStateCount += 1
    defer { onRemoteStateBuilt?() }
    return remoteState
  }

  func controlSpawn(
    workspaceId: UUID?, cwd: String?, command: String?, selects: Bool, openedByJob: Bool
  ) -> Result<Int, ControlError> {
    spawns.append(
      Spawn(
        workspaceId: workspaceId, cwd: cwd, command: command, selects: selects,
        openedByJob: openedByJob))
    if let failure = domainFailure { return .failure(failure) }
    return .success(spawnedTabId)
  }

  func controlSpawnAgent(
    command: String?, workspaceId: UUID?, cwd: String?, prompt: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError> {
    agentSpawns.append(
      AgentSpawn(
        command: command, sessionId: nil, workspaceId: workspaceId, cwd: cwd, prompt: prompt,
        openedByJob: openedByJob))
    return launch(tabId: 4344, command: command ?? "codex")
  }

  func controlResumeAgent(
    command: String, sessionId: String, workspaceId: UUID?, cwd: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError> {
    agentSpawns.append(
      AgentSpawn(
        command: command, sessionId: sessionId, workspaceId: workspaceId, cwd: cwd, prompt: nil,
        openedByJob: openedByJob))
    return launch(tabId: 4347, command: command)
  }

  func controlStartOptions(workspaceId: UUID) throws(ControlError) -> StartOptions {
    if let domainFailure { throw domainFailure }
    return startOptions
  }

  func controlStartSources(_ request: StartSourcesRequest) async throws(ControlError)
    -> StartSources
  {
    startSourcesRequests.append(request)
    if let domainFailure { throw domainFailure }
    return startSources
  }

  func controlStartConversation(_ request: StartConversationRequest) throws(ControlError)
    -> RemoteRequestLog.Started<StartConversationReply>
  {
    startRequests.append(request)
    if let domainFailure { throw domainFailure }
    return RemoteRequestLog.Started(
      ifInterrupted: StartConversationReply(outcome: .unknown, tabId: spawnedTabId)
    ) { [startOutcome] _ in await startOutcome() }
  }

  private func launch(tabId: Int, command: String) -> Result<
    AgentLaunch, ControlError
  > {
    if let failure = domainFailure { return .failure(failure) }
    if let customAgentLaunch { return .success(customAgentLaunch(tabId, command)) }
    return .success(
      AgentLaunch(
        tabId: tabId, workspaceId: Self.workspaceId,
        agent: ResolvedAgent(command: command, source: .detected(path: "/fake/bin/\(command)"))))
  }

  var promptSideEffect: (() -> Void)?

  func controlPromptAgent(tab: WorkspaceTab, terminal: TerminalTabBody, text: String)
    -> ControlError?
  {
    prompts.append(Prompt(tabId: tab.id, text: text))
    if let failure = domainFailure { return failure }
    promptSideEffect?()
    return nil
  }

  func controlActivateWorkspace(workspaceId: UUID) -> (activeWorkspaceId: UUID, tabIds: [Int])? {
    activatedWorkspaceIds.append(workspaceId)
    return activateResult
  }

  func controlFocusTab(tabId: Int) -> Result<Any, ControlError> {
    focusedTabIds.append(tabId)
    return outcome(["ok": true])
  }

  func controlCloseTab(tabId: Int) -> Result<Any, ControlError> {
    closedTabIds.append(tabId)
    return outcome(["ok": true])
  }

  func controlOpenFile(tabId: Int, path: String) -> Result<Any, ControlError> {
    openedFiles.append((tabId, path))
    return outcome(["ok": true])
  }

  func controlOpenDiff(tabId: Int, path: String, kind: EditorDiff.Kind) -> Result<Any, ControlError>
  {
    openedDiffs.append(OpenedDiff(tabId: tabId, path: path, kind: kind))
    return outcome(["ok": true])
  }

  func controlCompletionUpdate(tabId: Int, buffer: String, cursor: Int) {}

  func controlCompletionAccept(tabId: Int?, advance: Bool) -> Result<Any, ControlError> {
    outcome(["buffer": NSNull()])
  }

  func controlCompletionEnd(tabId: Int) {}

  func controlConfigList(workspaceId: UUID?) -> Result<Any, ControlError> {
    configLists.append(workspaceId)
    return outcome(["settings": []])
  }

  func controlConfigSet(key: String, value: Any, scope: String, workspaceId: UUID?)
    -> Result<Any, ControlError>
  {
    configSets.append(ConfigSet(key: key, value: value, scope: scope, workspaceId: workspaceId))
    return outcome(["ok": true, "key": key, "value": value, "scope": scope])
  }

  func controlCreateWorkspace(name: String, rootPath: String?, openedByJob: Bool)
    -> Result<Any, ControlError>
  {
    createdWorkspaces.append(
      CreatedWorkspace(name: name, rootPath: rootPath, openedByJob: openedByJob))
    return outcome(
      ["workspaceId": Self.workspaceId.uuidString, "name": name, "rootPath": rootPath ?? "/tmp"])
  }

  func controlRenameWorkspace(workspaceId: UUID, name: String) -> Result<Any, ControlError> {
    renamedWorkspaces.append(RenamedWorkspace(workspaceId: workspaceId, name: name))
    return outcome(["ok": true])
  }

  func controlSetWorkspaceRoot(workspaceId: UUID, rootPath: String) -> Result<Any, ControlError> {
    workspaceRoots.append(WorkspaceRoot(workspaceId: workspaceId, rootPath: rootPath))
    return outcome(["ok": true])
  }

  func controlRemoveWorkspace(workspaceId: UUID) -> Result<Any, ControlError> {
    removedWorkspaceIds.append(workspaceId)
    return outcome(["ok": true])
  }

  func controlRestoreSessions(sessionIds: [String], openedByJob: Bool) -> Result<Any, ControlError>
  {
    restoredSessions.append(RestoredSessions(sessionIds: sessionIds, openedByJob: openedByJob))
    return outcome(["results": sessionIds.map { ["sessionId": $0, "status": "restored"] }])
  }

  func controlOpenConversation(
    _ conversations: [StepConversation]
  ) -> Result<[String: Any], ControlError> {
    .success(["ok": true, "tabId": 7])
  }
}
