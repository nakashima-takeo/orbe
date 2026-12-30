import AppKit

extension WindowController {
  func showWorktreePalette() {
    if model.overlay == .worktreePalette {
      model.worktreePalette?.focus()
      return
    }
    let workspace = current
    let p = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: store.baseDirectory(inWorkspaceAt: store.activeWorkspace), model: p,
      localization: localization,
      worktreeTemplate: settingsStore.effective(override: workspace.settingsOverride)[
        SettingKeys.worktreeDir],
      usage: { [weak self] in self?.worktreeUsage() ?? WorktreeUsage() },
      awaitsTabs: terminals.isListing, previousBase: workspace.lastWorktreeBase, openLists: .shared)
    let guiAgents = session.resolveGUIAgentState(in: workspace)
    p.setTargets(agents: guiAgents.options, defaultCommand: guiAgents.defaultCommand)
    p.onDismiss = { [weak self, weak p] in
      guard let self, let p, self.isActiveWorktreePalette(p) else { return }
      self.dismissPalette()
    }
    p.onOpenURL = { [weak self, weak p] url in
      guard let self, let p, self.isActiveWorktreePalette(p) else { return }
      ExternalOpener.open(url)
    }
    p.onCheckBranchName = { [weak self, weak p] name in
      guard let self, let p, self.isActiveWorktreePalette(p) else { return }
      self.model.worktreePaletteProvider?.checkBranchName(name)
    }
    wireWorktreeExecution(p, workspace)
    wireWorktreeClean(p, workspace)
    wireWorktreePaletteRefresh(p, workspace)

    model.worktreePalette = p
    model.worktreePaletteProvider = provider
    model.overlay = .worktreePalette
    provider.load()
    p.focus()
    reconfirmFocusNextTick()
  }

  private func isActiveWorktreePalette(_ palette: WorktreePaletteModel) -> Bool {
    model.overlay == .worktreePalette && model.worktreePalette === palette
  }

  private func wireWorktreeExecution(_ p: WorktreePaletteModel, _ workspace: Workspace) {
    p.onExecute = { [weak self, weak p, weak workspace] destination, firstInput in
      guard let self, !self.isTerminatingHarness, let p, self.isActiveWorktreePalette(p),
        let provider = self.model.worktreePaletteProvider, !p.isPreparing,
        let target = p.selectedTarget
      else { return }
      let launch = WorktreePaletteLaunch(
        target: target, firstInput: firstInput, workspace: workspace)
      p.errorMessage = nil
      p.isPreparing = true
      provider.facts.prepareDirectory(for: destination) { [weak self, weak p] outcome in
        guard let self, !self.isTerminatingHarness else { return }
        if case .created(_, let base) = outcome, let workspace = launch.workspace {
          self.session.rememberWorktreeBase(base, in: workspace)
        }
        guard let p, self.isActiveWorktreePalette(p) else { return }
        switch outcome {
        case .resolved(let resolution):
          self.settleWorktreePalette(resolution, launch, for: p)
        case .created(let path, _):
          self.settleWorktreePalette(.ready(path), launch, for: p)
        case .staleBranch(let sync, let relativeDate):
          p.isPreparing = false
          p.enterRefresh(sync: sync, relativeDate: relativeDate, firstInput: firstInput)
        }
      }
    }
  }

  private func openResolvedDirectory(
    _ dir: String, target: WorktreePaletteTarget,
    firstInput: WorktreePaletteFirstInput.Subject? = nil, in workspace: Workspace?,
    dismissing palette: WorktreePaletteModel
  ) {
    guard !isTerminatingHarness, isActiveWorktreePalette(palette) else { return }
    dismissPalette()
    guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
    switch target {
    case .agent(.cli(let agent)):
      session.openTab(
        workspaceIndex: index, cwd: dir,
        command: AgentCatalog.startCommand(
          agent,
          firstInput: firstInput.map { WorktreePaletteFirstInput.text(for: $0, l10n: localization) }
        ),
        env: agentLauncher.launchEnvironment)
    case .agent(.harness):
      session.launchHarnessTab(
        workspaceIndex: index, cwd: dir,
        firstInput: firstInput.map { WorktreePaletteFirstInput.text(for: $0, l10n: localization) })
    case .shell:
      session.openTab(workspaceIndex: index, cwd: dir)
    }
    DispatchQueue.main.async { [weak self] in self?.focusSelection() }
  }

  private func settleWorktreePalette(
    _ resolution: WorktreeRepoFacts.DirectoryResolution, _ launch: WorktreePaletteLaunch,
    for palette: WorktreePaletteModel
  ) {
    guard !isTerminatingHarness, isActiveWorktreePalette(palette) else { return }
    switch resolution {
    case .ready(let dir):
      palette.isPreparing = false
      openResolvedDirectory(
        dir, target: launch.target, firstInput: launch.firstInput, in: launch.workspace,
        dismissing: palette)
    case .failed(let message):
      palette.failPreparation(message)
    }
  }

  private func wireWorktreePaletteRefresh(_ p: WorktreePaletteModel, _ workspace: Workspace) {
    p.onSettleStale = { [weak self, weak p, weak workspace] choice, sync in
      guard let self, !self.isTerminatingHarness, let p, self.isActiveWorktreePalette(p),
        let provider = self.model.worktreePaletteProvider, let target = p.selectedTarget,
        let refresh = p.refresh
      else { return }
      let launch = WorktreePaletteLaunch(
        target: target, firstInput: refresh.firstInput, workspace: workspace)
      switch choice {
      case .asIs:
        provider.facts.createLocalBranchWorktree(name: sync.name) { [weak self, weak p] result in
          guard let p else { return }
          self?.settleWorktreePalette(result, launch, for: p)
        }
      case .refreshed:
        provider.facts.refreshAndCreate(
          sync,
          creating: { [weak self, weak p, weak refresh] in
            guard let self, let p, self.isActiveWorktreePalette(p), let refresh,
              p.refresh === refresh
            else { return }
            refresh.beginCreating()
          },
          completion: { [weak self, weak p, weak refresh] result in
            guard let self, !self.isTerminatingHarness, let p, self.isActiveWorktreePalette(p)
            else { return }
            switch result {
            case .failure(let failure):
              guard let refresh, p.refresh === refresh else { return }
              refresh.fail(failure)
            case .success(let resolution):
              self.settleWorktreePalette(resolution, launch, for: p)
            }
          })
      }
    }
  }

  private func wireWorktreeClean(_ p: WorktreePaletteModel, _ workspace: Workspace) {
    p.onCleanExecute = { [weak self, weak p] requests, token in
      guard let self, !self.isTerminatingHarness, let p, self.isActiveWorktreePalette(p),
        let provider = self.model.worktreePaletteProvider
      else { return }
      provider.deleteWorktrees(requests, token: token) { [weak self, weak p] progress in
        guard let self, let p, self.isActiveWorktreePalette(p), p.clean.runToken === token
        else { return }
        switch progress {
        case .started(let path): p.clean.markRunning(path: path)
        case .finished(let path, let outcome): p.clean.markFinished(path: path, outcome: outcome)
        }
      } completion: { [weak self, weak p] in
        guard let self, let p, self.isActiveWorktreePalette(p), p.clean.runToken === token
        else { return }
        p.settleCleanRun()
      }
    }
    p.onOpenWorktree = { [weak self, weak p, weak workspace] path in
      guard let self, let p, self.isActiveWorktreePalette(p), let target = p.selectedTarget
      else { return }
      self.openResolvedDirectory(path, target: target, in: workspace, dismissing: p)
    }
  }

  private func worktreeUsage() -> WorktreeUsage {
    var usage = windowUsage()
    usage.jobs = foldersUsedByJobs?() ?? []
    return usage
  }

  func windowUsage() -> WorktreeUsage {
    let active = activeTab
    return WorktreeUsage(
      tabs: store.allTabs().map { ref in
        WorktreeTabSnapshot(
          cwd: worktreeSnapshotCwd(for: ref.tab),
          title: ref.tab.displayTitle(workspaceRoot: workspaces[ref.workspaceIndex].rootPath),
          agentState: ref.tab.agentState, isActive: ref.tab === active)
      },
      unsavedDocuments: MainActor.assumeIsolated { unsavedDocuments().map(\.url.path) })
  }

  private func worktreeSnapshotCwd(for tab: WorkspaceTab) -> String {
    guard !isTerminatingHarness, !tab.activated, let body = tab.harnessBody,
      case .dormant = body.binding
    else {
      return tab.cwd
    }
    let canonical: String? = MainActor.assumeIsolated {
      harnessConversationStore.readOnlyCanonicalCwd(for: body.conversationId.uuidString)
    }
    return canonical ?? tab.cwd
  }
}

private struct WorktreePaletteLaunch {
  let target: WorktreePaletteTarget
  let firstInput: WorktreePaletteFirstInput.Subject?
  weak var workspace: Workspace?
}
