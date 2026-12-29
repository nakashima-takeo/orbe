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
    let guiAgents = resolveGUIAgentState(in: workspace)
    p.setTargets(agents: guiAgents.options, defaultCommand: guiAgents.defaultCommand)
    p.onDismiss = { [weak self] in self?.dismissPalette() }

    p.onExecute = { [weak self, weak workspace] destination, firstInput in
      guard let self, !self.isTerminatingHarness, let p = self.model.worktreePalette,
        let provider = self.model.worktreePaletteProvider
      else { return }
      guard !p.isPreparing else { return }
      guard let target = p.selectedTarget else { return }
      let launch = WorktreePaletteLaunch(
        target: target, firstInput: firstInput, workspace: workspace)
      p.errorMessage = nil
      p.isPreparing = true
      provider.facts.prepareDirectory(for: destination) { [weak self] outcome in
        guard let self, !self.isTerminatingHarness, let p = self.model.worktreePalette else {
          return
        }
        switch outcome {
        case .resolved(let resolution):
          self.settleWorktreePalette(resolution, launch)
        case .created(let path, let base):
          if let workspace = launch.workspace { self.rememberWorktreeBase(base, in: workspace) }
          self.settleWorktreePalette(.ready(path), launch)
        case .staleBranch(let sync, let relativeDate):
          p.isPreparing = false
          p.enterRefresh(sync: sync, relativeDate: relativeDate, firstInput: firstInput)
        }
      }
    }
    p.onOpenURL = { ExternalOpener.open($0) }
    p.onCheckBranchName = { [weak self] name in
      self?.model.worktreePaletteProvider?.checkBranchName(name)
    }
    wireWorktreeClean(p, workspace)
    wireWorktreePaletteRefresh(p, workspace)

    model.worktreePalette = p
    model.worktreePaletteProvider = provider
    model.overlay = .worktreePalette
    provider.load()
    p.focus()
    reconfirmFocusNextTick()
  }

  private func openResolvedDirectory(
    _ dir: String, target: WorktreePaletteTarget,
    firstInput: WorktreePaletteFirstInput.Subject? = nil, in workspace: Workspace?
  ) {
    guard !isTerminatingHarness else { return }
    dismissPalette()
    guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
    switch target {
    case .agent(.cli(let agent)):
      openTab(
        workspaceIndex: index, cwd: dir,
        command: AgentCatalog.startCommand(
          agent,
          firstInput: firstInput.map { WorktreePaletteFirstInput.text(for: $0, l10n: localization) }
        ),
        env: agentLauncher.launchEnvironment)
    case .agent(.harness):
      launchHarnessTab(
        workspaceIndex: index, cwd: dir,
        firstInput: firstInput.map { WorktreePaletteFirstInput.text(for: $0, l10n: localization) })
    case .shell:
      openTab(workspaceIndex: index, cwd: dir)
    }
    DispatchQueue.main.async { [weak self] in self?.focusSelection() }
  }

  private func settleWorktreePalette(
    _ resolution: WorktreeRepoFacts.DirectoryResolution, _ launch: WorktreePaletteLaunch
  ) {
    guard !isTerminatingHarness, let p = model.worktreePalette else { return }
    switch resolution {
    case .ready(let dir):
      p.isPreparing = false
      openResolvedDirectory(
        dir, target: launch.target, firstInput: launch.firstInput, in: launch.workspace)
    case .failed(let message):
      p.failPreparation(message)
    }
  }

  private func wireWorktreePaletteRefresh(_ p: WorktreePaletteModel, _ workspace: Workspace) {
    p.onSettleStale = { [weak self, weak workspace] choice, sync in
      guard let self, !self.isTerminatingHarness, let p = self.model.worktreePalette,
        let provider = self.model.worktreePaletteProvider, let target = p.selectedTarget
      else { return }
      let launch = WorktreePaletteLaunch(
        target: target, firstInput: p.refresh?.firstInput, workspace: workspace)
      switch choice {
      case .asIs:
        provider.facts.createLocalBranchWorktree(name: sync.name) { [weak self] resolution in
          self?.settleWorktreePalette(resolution, launch)
        }
      case .refreshed:
        provider.facts.refreshAndCreate(
          sync, creating: { [weak self] in self?.model.worktreePalette?.refresh?.beginCreating() },
          completion: { [weak self] result in
            guard let self, !self.isTerminatingHarness else { return }
            switch result {
            case .failure(let failure): self.model.worktreePalette?.refresh?.fail(failure)
            case .success(let resolution):
              self.settleWorktreePalette(resolution, launch)
            }
          })
      }
    }
  }

  private func wireWorktreeClean(_ p: WorktreePaletteModel, _ workspace: Workspace) {
    p.onCleanExecute = { [weak self] requests, token in
      guard let self, !self.isTerminatingHarness,
        let provider = self.model.worktreePaletteProvider
      else { return }
      provider.deleteWorktrees(requests, token: token) { [weak self] progress in
        guard let clean = self?.model.worktreePalette?.clean else { return }
        switch progress {
        case .started(let path): clean.markRunning(path: path)
        case .finished(let path, let outcome): clean.markFinished(path: path, outcome: outcome)
        }
      } completion: { [weak self] in
        self?.model.worktreePalette?.settleCleanRun()
      }
    }
    p.onOpenWorktree = { [weak self, weak workspace] path in
      guard let self, let p = self.model.worktreePalette, let target = p.selectedTarget else {
        return
      }
      self.openResolvedDirectory(path, target: target, in: workspace)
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
