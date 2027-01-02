import Foundation
import OrbeRemoteWire

protocol ControlTarget: ControlHarnessTarget, ControlHarnessPluginTarget {
  func controlListWorkspaces() -> [[String: Any]]
  func controlListTabs(workspaceId: UUID?) -> Result<[[String: Any]], ControlError>
  func controlListAgents(workspaceId: UUID?) -> Result<[[String: Any]], ControlError>
  func controlRemoteState() -> RemoteState
  func controlRequest(id: String) -> Result<RemoteRequestContent, ControlError>
  func controlAnswerRequest(_ answer: RemoteRequestAnswer, from deviceKey: Data)
    -> Result<RemoteAnswerOutcome, ControlError>
  @MainActor
  func controlAwaitRequestAnswer(_ request: ClaudeRequest, id: String) async
    -> WaitingRequestHook.Outcome
  func controlEndRequest(id: String)
  func controlShowRequest(id: String)
  // 画面に出ていない確認があり、読み取りも入力もまだできないとき、エラーを返す。
  func controlShowRequests(in tab: WorkspaceTab) -> ControlError?
  func controlResolveTab(_ id: Int) -> WorkspaceTab?
  func controlReadConversation(tabId: Int) -> Result<RemoteConversation, ControlError>
  func controlSpawn(
    workspaceId: UUID?, cwd: String?, command: String?, selects: Bool, openedByJob: Bool
  ) -> Result<Int, ControlError>
  func controlSpawnAgent(
    command: String?, workspaceId: UUID?, cwd: String?, prompt: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError>
  func controlResumeAgent(
    command: String, sessionId: String, workspaceId: UUID?, cwd: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError>
  func controlStartOptions(workspaceId: UUID) throws(ControlError) -> StartOptions
  @MainActor func controlStartSources(_ request: StartSourcesRequest) async throws(ControlError)
    -> StartSources
  func controlStartConversation(_ request: StartConversationRequest) throws(ControlError)
    -> RemoteRequestLog.Started<StartConversationReply>
  @MainActor func controlCancelStart(_ startId: UUID) -> RemoteRequestLog.Started<CancelStartReply>
  @MainActor func controlDismissFailedStart(tabId: Int, stateChangedAt: RemoteTimestamp)
  @MainActor func controlSendInstruction(_ request: SendInstructionRequest) throws(ControlError)
    -> RemoteRequestLog.Started<SendInstructionReply>
  @MainActor
  func controlCancelInstruction(_ request: CancelInstructionRequest) throws(ControlError)
    -> CancelInstructionReply
  @MainActor func controlMarkRead(_ request: MarkReadRequest) throws(ControlError) -> MarkReadReply
  func controlPromptAgent(tab: WorkspaceTab, terminal: TerminalTabBody, text: String)
    -> ControlError?
  func controlActivateWorkspace(workspaceId: UUID) -> (activeWorkspaceId: UUID, tabIds: [Int])?
  func controlFocusTab(tabId: Int) -> Result<Any, ControlError>
  func controlCloseTab(tabId: Int) -> Result<Any, ControlError>
  func controlConfigList(workspaceId: UUID?) -> Result<Any, ControlError>
  func controlConfigSet(key: String, value: Any, scope: String, workspaceId: UUID?)
    -> Result<Any, ControlError>
  func controlCreateWorkspace(name: String, rootPath: String?, openedByJob: Bool)
    -> Result<Any, ControlError>
  func controlRenameWorkspace(workspaceId: UUID, name: String) -> Result<Any, ControlError>
  func controlSetWorkspaceRoot(workspaceId: UUID, rootPath: String) -> Result<Any, ControlError>
  func controlRemoveWorkspace(workspaceId: UUID) -> Result<Any, ControlError>
  func controlRestoreSessions(sessionIds: [String], openedByJob: Bool) -> Result<Any, ControlError>
}

protocol ControlScreen: AnyObject {
  func controlOpenFile(tabId: Int, path: String) -> Result<Any, ControlError>
  func controlOpenDiff(tabId: Int, path: String, kind: EditorDiff.Kind) -> Result<Any, ControlError>
  func controlCompletionUpdate(tabId: Int, buffer: String, cursor: Int)
  func controlCompletionAccept(tabId: Int?, advance: Bool) -> Result<Any, ControlError>
  func controlCompletionEnd(tabId: Int)
}

struct ControlError: Error {
  let code: Int
  let message: String
}
