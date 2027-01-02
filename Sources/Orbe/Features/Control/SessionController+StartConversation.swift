import Foundation
import OrbeRemoteWire

extension SessionController {
  static let agentsNotDetected = ControlError(
    code: -32000, message: "agents not detected yet; retry shortly")
  private static let conversationStartLimit: Duration = .seconds(15)

  private struct StartRefusal: Error {
    let reason: L10nKey
  }

  enum ConversationOpening {
    case opened(WorkspaceTab)
    case failed(String)

    fileprivate var reply: StartConversationReply {
      switch self {
      case .opened(let tab): StartConversationReply(outcome: .unknown, tabId: tab.id)
      case .failed(let reason): StartConversationReply(outcome: .failed, message: reason)
      }
    }
  }

  func controlStartOptions(workspaceId: UUID) throws(ControlError) -> StartOptions {
    let workspace = try workspaces[startWorkspaceIndex(workspaceId)]
    guard agentLauncher.hasResolvedCatalog else {
      throw Self.agentsNotDetected
    }
    let defaultOption = resolveGUIAgentState(in: workspace).defaultOption
    return StartOptions(
      agents: startOptions(in: workspace).map {
        StartOptions.Agent(id: $0.command, isDefault: $0 == defaultOption)
      })
  }

  @MainActor
  func controlStartSources(
    _ request: StartSourcesRequest
  ) async throws(ControlError) -> StartSources {
    let workspace = try workspaces[startWorkspaceIndex(request.workspaceId)]
    let sources = startSources(in: workspace, purpose: .listingForDevice)
    do throws(GitFailure) {
      return request.refresh ?? true
        ? try await sources.refreshedCandidates(clock: clock)
        : try await sources.localCandidates()
    } catch {
      throw ControlError(
        code: -32000, message: "cannot check the git repository: \(error.englishText)")
    }
  }

  func controlStartConversation(
    _ request: StartConversationRequest
  ) throws(ControlError) -> RemoteRequestLog.Started<StartConversationReply> {
    let workspace = try workspaces[startWorkspaceIndex(request.workspaceId)]
    do throws(StartRefusal) {
      let option = try startOption(for: request.agent, in: workspace)
      if let source = request.source {
        let open = { (folder: String) throws(StartRefusal) -> WorkspaceTab in
          try self.openConversation(option, prompt: request.prompt, at: folder, in: workspace)
        }
        return start(from: source, requestId: request.requestId, in: workspace, open: open)
      }
      let tab = try openConversation(
        option, prompt: request.prompt, at: workspace.rootPath, in: workspace)
      return RemoteRequestLog.Started(
        ifInterrupted: ConversationOpening.opened(tab).reply
      ) { progress in await self.reply(for: tab, progress) }
    } catch {
      let reply = ConversationOpening.failed(localization.string(error.reason)).reply
      return RemoteRequestLog.Started(ifInterrupted: reply) { _ in reply }
    }
  }

  private func start(
    from source: String, requestId: UUID, in workspace: Workspace,
    open: @escaping @MainActor (_ folder: String) throws(StartRefusal) -> WorkspaceTab
  ) -> RemoteRequestLog.Started<StartConversationReply> {
    RemoteRequestLog.Started(
      ifInterrupted: StartConversationReply(outcome: .unknown)
    ) { progress in
      let creation = WorktreeDeviceCreation(requestId: requestId, hasTab: self.hasTab)
      let sources = self.startSources(in: workspace, purpose: .startForDevice(creation))
      let opening = Task { @MainActor in
        let opening = await self.prepareAndOpen(source, sources, creation, progress, open: open)
        self.worktreeStarts[requestId] = nil
        if case .failed = opening { progress.save(opening.reply) }
        return opening
      }
      self.worktreeStarts[requestId] = WorktreeStart(
        creation: creation, sources: sources, opening: opening)
      let opened = await opening.value
      guard case .opened(let tab) = opened else { return opened.reply }
      return await self.reply(for: tab, progress)
    }
  }

  @MainActor
  func controlCancelStart(_ startId: UUID) -> RemoteRequestLog.Started<CancelStartReply> {
    RemoteRequestLog.Started(ifInterrupted: CancelStartReply(outcome: .unknown)) { _ in
      guard let start = self.worktreeStarts[startId], start.creation.stopReason == nil else {
        return CancelStartReply(outcome: .notFound)
      }
      start.cancel(.conversationStartStopped)
      return switch await start.opening.value {
      case .opened: CancelStartReply(outcome: .notFound)
      case .failed: CancelStartReply(outcome: .cancelled)
      }
    }
  }

  @MainActor
  func controlDismissStart(tabId: Int, stateChangedAt: RemoteTimestamp) {
    guard let body = controlResolveTab(tabId)?.harnessBody,
      body.hasUnreadConnectFailure,
      body.connectFailureStateChangedAt.map(RemoteTimestamp.init) == stateChangedAt
    else { return }
    body.clearUnreadConnectFailure()
  }

  @MainActor
  private func prepareAndOpen(
    _ source: String, _ sources: WorktreeStartSourceProvider, _ creation: WorktreeDeviceCreation,
    _ progress: RemoteRequestLog.Progress<StartConversationReply>,
    open: @MainActor (_ folder: String) throws(StartRefusal) -> WorkspaceTab
  ) async -> ConversationOpening {
    switch await sources.prepare(source, by: creation, setTitle: progress.setTitle) {
    case .failed(let reason): return .failed(reason)
    case .ready(let folder):
      do throws(StartRefusal) {
        if let reason = creation.stopReason { throw StartRefusal(reason: reason) }
        if creation.made == nil,
          case .unavailable(let reason) = sources.planner.existingWorktree(at: folder)
        {
          return .failed(reason)
        }
        let opening = ConversationOpening.opened(try open(folder))
        progress.save(opening.reply)
        return opening
      } catch {
        let left = await sources.discard(creation)
        return .failed(([localization.string(error.reason)] + left).joined(separator: "\n"))
      }
    }
  }

  private func openConversation(
    _ option: AgentLaunchOption, prompt: String, at folder: String, in workspace: Workspace
  ) throws(StartRefusal) -> WorkspaceTab {
    guard workspaces.contains(where: { $0 === workspace }) else {
      throw StartRefusal(reason: .conversationStartWorkspaceClosed)
    }
    guard ControlDirectory.exists(folder) else { throw StartRefusal(reason: .wsFolderMissing) }
    guard
      let opened = openWorktree(
        at: folder, target: .agent(option), firstInput: prompt, in: workspace,
        selection: .unselected)
    else { throw StartRefusal(reason: .conversationStartQuitting) }
    opened.tab.harnessBody?.autoResendsFirstInput = false
    return opened.tab
  }

  @MainActor
  private func reply(
    for tab: WorkspaceTab, _ progress: RemoteRequestLog.Progress<StartConversationReply>
  ) async -> StartConversationReply {
    let reply = StartConversationReply(
      await conversationStart(of: tab, terminalLimit: Self.conversationStartLimit), tabId: tab.id)
    if reply.outcome != .started {
      whenConversationStarts(in: tab, progress.confirmStart)
    }
    return reply
  }

  private func startWorkspaceIndex(_ id: UUID) throws(ControlError) -> Int {
    guard let index = workspaces.firstIndex(where: { $0.id == id }) else {
      throw ControlError(code: -32004, message: "workspace not found")
    }
    return index
  }

  private func startOption(
    for agent: String, in workspace: Workspace
  ) throws(StartRefusal) -> AgentLaunchOption {
    guard !isTerminatingHarness else { throw StartRefusal(reason: .conversationStartQuitting) }
    guard agentLauncher.hasResolvedCatalog else {
      throw StartRefusal(reason: .conversationStartDetecting)
    }
    guard let option = startOptions(in: workspace).first(where: { $0.command == agent }) else {
      throw StartRefusal(reason: .conversationStartAgentUnavailable)
    }
    guard ControlDirectory.exists(workspace.rootPath) else {
      throw StartRefusal(reason: .wsFolderMissing)
    }
    guard !option.isCLI || terminals.canStartTerminals else {
      throw StartRefusal(reason: .conversationStartTerminalsUnavailable)
    }
    return option
  }

  private func startOptions(in workspace: Workspace) -> [AgentLaunchOption] {
    resolveGUIAgentState(in: workspace).options.filter {
      $0.isCLI || canLaunchHarness(in: workspace)
    }
  }

  private func canLaunchHarness(in workspace: Workspace) -> Bool {
    let (draft, inspection) = makeInitialDraft(for: workspace)
    if case .launch = inspection.resolveRootLaunch(for: draft) { return true }
    return false
  }
}

extension StartConversationReply {
  fileprivate init(_ start: ConversationStart, tabId: Int) {
    switch start {
    case .started: self.init(outcome: .started, tabId: tabId)
    case .blocked(let reason, let at):
      self.init(
        outcome: .notStarted, tabId: tabId, message: reason,
        stateChangedAt: at.map(RemoteTimestamp.init))
    case .timedOut: self.init(outcome: .notStarted, tabId: tabId)
    case .failed(let reason, let at):
      self.init(
        outcome: .failed, tabId: tabId, message: reason,
        stateChangedAt: at.map(RemoteTimestamp.init))
    }
  }
}
