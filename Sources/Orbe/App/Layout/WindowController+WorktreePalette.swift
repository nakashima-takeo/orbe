import AppKit

/// worktree パレットの提示と、決定から worktree の用意・タブの起動までの配線。
extension WindowController {
  /// キーとタブ行の末尾の `worktree` ボタンで、worktree パレット（worktree/branch から起動）を開く。
  /// git の一覧・フィルタ・⇥ 起動先切替（agent/shell）・⇧⇥ ベース切替・Enter 実行（worktree 解決＋
  /// 新タブ起動。Issue・PR からは最初の入力つき）・ブラウザで開く・掃除・最新化を配線する。
  ///
  /// パレットは開いた時点の workspace に結び付く。リポジトリを探す基点・タブを開く先・前回のベースの読み書き・
  /// worktree の作成先の設定は、どれもこの workspace から引く——作成中（fetch の着地待ちで数秒かかりうる）に
  /// 別の workspace へ切り替わっても、別の workspace にタブが開いたり、その「前回」が書き換わったりしない。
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
      previousBase: workspace.lastWorktreeBase, openLists: .shared)
    let guiAgents = resolveGUIAgentState(in: workspace)
    p.setTargets(agents: guiAgents.options, defaultCommand: guiAgents.defaultCommand)
    p.onDismiss = { [weak self] in self?.dismissPalette() }

    // クロージャは兄弟パレット同様 [weak self] のみとし、p/provider は self.model 経由で辿る
    // （p が onExecute を保持するため、p を強参照すると開くたびに自己循環でリークする）。workspace は弱く持つ
    // （開いている間に消えたら、タブを開かない）。
    p.onExecute = { [weak self, weak workspace] destination, firstInput in
      guard let self, !self.isTerminatingHarness, let p = self.model.worktreePalette,
        let provider = self.model.worktreePaletteProvider
      else { return }
      // 作成中の再入を弾く（Enter 連打で git worktree add が二重に走るのを防ぐ）。
      guard !p.isPreparing else { return }
      // targets は常に非空（shell が常在）のため実質常に成立。非同期 completion で使うため値で capture する。
      guard let target = p.selectedTarget else { return }
      let launch = WorktreePaletteLaunch(
        target: target, firstInput: firstInput, workspace: workspace)
      p.errorMessage = nil
      p.isPreparing = true  // 進捗表示 ON。非同期 worktree 作成の待機中だけフッターにスピナが出る。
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
          // 作っていない。一覧の旗を下ろして最新化画面へ（以後の busy は画面の相が持つ）。
          p.isPreparing = false
          p.enterRefresh(sync: sync, relativeDate: relativeDate, firstInput: firstInput)
        }
      }
    }
    p.onOpenURL = { NSWorkspace.shared.open($0) }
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
    reconfirmFocusNextTick()  // 別 overlay からの遷移で去りゆくカードの teardown に勝つ
  }

  /// 解決済みディレクトリで新タブを起こす唯一の 1 本（Enter の実行と掃除の `o タブで開く` が共に通る）。
  /// 開く先はパレットが結び付いた workspace で、位置は実行時に引き直す。その workspace が既に消えていたら
  /// 開かない。
  /// `dismissPalette()` ＋次 tick の `focusSelection()` の 2 点セットは、WorktreePaletteOverlay
  /// （focus を握る TextField 入り）の SwiftUI teardown が非同期で、同期のフォーカス確定の後に
  /// first responder を奪いうるという既知の事情への手当てなので、2 箇所に複製しない。
  /// 最初の入力の元（Issue・PR の ID と種別）は、起動先が agent のときだけ文に組んで渡す（shell には渡さない）。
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
      // command を渡さない＝既定シェル起動。
      openTab(workspaceIndex: index, cwd: dir)
    }
    DispatchQueue.main.async { [weak self] in self?.focusSelection() }
  }

  /// 解決の終端（一覧の Enter・最新化画面の 2 択が共に通る）。開けたら起動し、失敗はモデルが畳む。
  private func settleWorktreePalette(
    _ resolution: WorktreeRepoFacts.DirectoryResolution, _ launch: WorktreePaletteLaunch
  ) {
    guard !isTerminatingHarness, let p = model.worktreePalette else { return }
    switch resolution {
    case .ready(let dir):
      // 同期 .ready（既存 worktree 等）では true→dismiss が 1 tick で走り palette が破棄され無描画。
      p.isPreparing = false
      openResolvedDirectory(
        dir, target: launch.target, firstInput: launch.firstInput, in: launch.workspace)
    case .failed(let message):
      p.failPreparation(message)
    }
  }

  /// 最新化画面の 2 択を配線する。手順（fetch → fast-forward → 作成）はリポジトリの事実の層が持ち、ここは
  /// 進行（作成が始まった）と終端をモデルへ流すだけ。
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

  /// 掃除の削除の実行をモデルにつなぐ。1 件ごとの進捗をモデルへ送り、削除後の git の列挙の再取得が着地したら、
  /// 削除の終わり方はモデルが決める（失敗が無ければ選択画面へ戻って掃除に留まり、あれば一部失敗画面へ進む）。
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
    // 失敗した worktree は解決済みのパスなので `prepareDirectory` を通さない。
    p.onOpenWorktree = { [weak self, weak workspace] path in
      guard let self, let p = self.model.worktreePalette, let target = p.selectedTarget else {
        return
      }
      self.openResolvedDirectory(path, target: target, in: workspace)
    }
  }

  /// 今の worktree の使われ方。
  private func worktreeUsage() -> WorktreeUsage {
    var usage = windowUsage()
    usage.jobs = foldersUsedByJobs?() ?? []
    return usage
  }

  /// 使われ方のうち、この画面が開いているもの。全 workspace（休眠を含む）のタブ（cwd・表示名・agent の状態・アクティブか）と未保存の文書。
  /// 掃除の「使用中」の判定材料で、タブは Branches の一覧の割り当ての材料でもある。
  /// 休眠ハーネスタブはエントリ復号・`faultIfBroken` 副作用なしの軽量照会で DB 正本 `cwd` を優先し、
  /// 取得できない場合のみキャッシュ `cwd` へフォールバックする。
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

/// worktree パレットの決定（一覧の ↵・最新化画面の決定）の時点で捕まえる、起動の値。
private struct WorktreePaletteLaunch {
  let target: WorktreePaletteTarget
  let firstInput: WorktreePaletteFirstInput.Subject?
  weak var workspace: Workspace?
}
