import AppKit

/// 新タブの生成（`openTab`）と、背景 workspace での surface 起こし（`materializeOffscreen`）。
extension WindowController {
  /// `openTab` が起こした 1 枚の宛先 id 一式。制御 API の応答（`{tabId, workspaceId}`）は
  /// これをそのまま写す。
  struct OpenedTab {
    let tabId: Int
    let workspaceId: UUID
  }

  /// `openTab` が起こしたタブの見せ方。ウィンドウは、エディターを開いているかを前面の workspace の分だけ持つので、`.editor` が
  /// 効くのは前面の workspace に足すときだけ（前面でなければ `.terminal` と同じ）。
  enum NewTabSelection {
    /// 選んで端末で見せる。
    case terminal
    /// 選んでエディターで見せる（⌘E）。
    case editor
    /// 選ばずに起こす（`wakeUnselected`）。人が見ている workspace とタブを変えずに、裏でタブを起こす経路
    /// （`start_task`・`select: false` の `spawn`）が使う。
    case unselected
  }

  /// 新タブを 1 枚起こす唯一の経路。GUI（初回起動・⌘T・タブが無いときの ⌘E・エージェント起動・タブ追加メニュー・worktree パレット（キー・
  /// タブ行の `worktree` ボタン）・workspace 作成）と制御 API（spawn / spawn_agent / resume_agent）が同じ本体を通る——起動の
  /// され方が経路ごとに割れると、その差は「GUI からは動くが CLI からは動かない」という形で後から必ず出る。
  ///
  /// `cwd` に nil を渡すと対象 workspace の基点（`baseDirectory(inWorkspaceAt:)`）で起こす。戻り値は、作ったタブの id と
  /// workspace の id で、workspaceIndex が範囲外ならタブを作らず nil。見せ方は `selection`。
  @discardableResult
  func openTab(
    workspaceIndex: Int, cwd: String?, command: String? = nil, env: [String: String] = [:],
    selection: NewTabSelection = .terminal
  ) -> OpenedTab? {
    guard workspaces.indices.contains(workspaceIndex) else { return nil }
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let group = group(for: initialCwd, in: workspaces[workspaceIndex])
    let tab = wire(TerminalTab(cwd: initialCwd, group: group, command: command, env: env))
    return place(tab, workspaceIndex: workspaceIndex, selection: selection)
  }

  /// 会話を新しいタブで再開する（続きから・`resume_agent`）。休眠のタブとして足して `openTab` と同じ規則で
  /// 起こすので、再開の組み立ては休眠のタブの起床（`makeTab` の resolver）の 1 か所を通る。開いた時点で会話のタブの
  /// 索引に載る（続けて同じ会話を開こうとしても、このタブが見つかる）。`firstInput` は会話の最初の入力。
  @discardableResult
  func openResumedTab(
    _ session: AgentSession, workspaceIndex: Int, cwd: String?, firstInput: String? = nil
  ) -> OpenedTab? {
    guard workspaces.indices.contains(workspaceIndex) else { return nil }
    let state = TabState(
      cwd: cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex), agent: session,
      explicitTitle: nil)
    let ws = workspaces[workspaceIndex]
    let tab = makeTab(from: state, group: group(for: state.cwd, in: ws), in: ws)
    if let firstInput { tab.addWakeInput(firstInput) }
    let opened = place(tab, workspaceIndex: workspaceIndex, selection: .terminal)
    refreshAgentSessionTabs()
    return opened
  }

  private func place(_ tab: TerminalTab, workspaceIndex: Int, selection: NewTabSelection)
    -> OpenedTab
  {
    if selection == .unselected {
      _ = store.insertTabUnselected(tab, intoWorkspaceAt: workspaceIndex)
      wakeUnselected(tab)
    } else {
      store.insertTab(tab, intoWorkspaceAt: workspaceIndex)  // 背景 WS はここで選択も新タブへ
      if workspaceIndex == activeWorkspace {
        // surface を起こす（mount）
        select(.tab(tab), inWorkspaceAt: workspaceIndex, inEditor: selection == .editor)
      } else {
        materializeOffscreen(tab, in: workspaces[workspaceIndex])
      }
    }
    scheduleSave()
    return OpenedTab(tabId: tab.id, workspaceId: workspaces[workspaceIndex].id)
  }

  /// `place` が足したばかりのタブの surface を、選ばずに起こす。
  /// 背景 workspace なら前面化せずに起こし（`materializeOffscreen`）、前面の workspace なら隠れタブとして mount する。
  /// 前面の workspace の選択がそのタブなら（空表示だった workspace に足したタブ）、隠すと「選んでいるタブが見えない」状態に
  /// なるので、描いて見せる。ボードを持つ workspace は空にならないので、そのタブはボードの裏で起きる。
  private func wakeUnselected(_ tab: TerminalTab) {
    guard
      let index = workspaces.firstIndex(where: { ws in ws.tabs.contains { $0 === tab } })
    else { return }
    let ws = workspaces[index]
    guard index == activeWorkspace else { return materializeOffscreen(tab, in: ws) }
    if ws.selectedTab === tab { return renderSelection() }
    mountTab(tab, in: ws)
    refreshChrome()
  }

  /// 背景 workspace に生えたタブの surface を、前面化せずに起こす。端末をその連の器へ差し（照合）、器ごと一瞬
  /// attach して外す。器に入っているのは materialize 済みの端末だけなので、同じ連の休眠タブは起きない。
  ///
  /// surface は「一度 window に attach された時点で誕生し、detach しても生き続ける」
  /// （`SurfaceView.viewDidMoveToWindow` は `surface == nil` の初回だけ生成し、解放は deinit のみ）。
  /// 可視である必要はない——隠れタブの遅延 mount が既にこの性質に依っている。よって「隠したまま
  /// 一瞬 attach して外す」と、workspace 切替で背景に回ったタブと**同一の状態**に着地する。
  /// アクティブ workspace は動かないので、手元の画面は切り替わらない。
  ///
  /// workspace 単位 keep-alive の遅延 mount（休眠 workspace の復元でシェルを N 個いきなり
  /// 起こさない）とは背反しない。あちらは「既にあるタブの復元」の方針で、こちらは「今まさに
  /// 作れと言われた 1 枚」だから。
  ///
  /// attach と detach を**同じ turn で完結できる**ことは実測で確かめてある（AppKit が
  /// `viewDidMoveToWindow` を `addSubview` の中で同期発火する）。ここが成立しているかの合否は
  /// `OrbeCliAgentProcessTests` の背景 workspace 1 本が持つ——外すと、返した tabId は
  /// 「画面が読めず入力も届かない」ものに退化する。同じテストが surface のサイズも見る。
  private func materializeOffscreen(_ tab: TerminalTab, in ws: Workspace) {
    guard store.recordMaterialization(of: tab, in: ws) else { return }
    // 素シェルを背景 workspace に起こす場合 `agentSlot` は変わらず、`activated` の反転だけが起きる。
    // ここで要求しないと減光解除が chrome 更新点（`flushChrome`）へ届かない。
    refreshChrome()
    reconcileContent()
    let view = tab.group.view
    view.isHidden = true
    // surface のサイズは `SurfaceScrollView.layout()` だけが配り、それが走るのは window の display
    // サイクル。同じ turn で detach する以上そのサイクルは来ないので、ここで同期に確定させる
    // ——さもないと `SurfaceView` は 0 サイズのまま `createSurface` を迎え、`updateSize` の
    // ゼロ面積ガードに弾かれて pty が libghostty 既定サイズのまま起きる（前面化するまで直らない）。
    fitToContent(view)
    tab.group.materialize()
    model.content.addSubview(view)  // viewDidMoveToWindow → createSurface
    view.removeFromSuperview()  // detach。surface は生存
  }

  /// AgentLauncher の利用可能エージェント・default agent 配線（読み＝アクティブ WS の実効値・書込＝⌘⇧A パレットは
  /// 実効値を決めている層、オンボーディングは global スコープの設定変更）。
  func configureAgentDefaults() {
    agentLauncher.availableAgentsProvider = { [weak self] in
      guard let self, self.workspaces.indices.contains(self.activeWorkspace) else { return [] }
      return self.availableAgents(in: self.current)
    }
    agentLauncher.configuredDefault = { [weak self] in
      self?.activeEffectiveSettings()[SettingKeys.defaultAgent]
    }
    agentLauncher.onSetDefault = { [weak self] command in self?.setDefaultAgent(command) }
    agentLauncher.onSetGlobalDefault = { [weak self] command in
      self?.applySetting(SettingChange(SettingKeys.defaultAgent, command), scope: .global)
    }
  }

  /// 指定 workspace で起動可能なエージェント一覧（PATH 検出 ∪ その workspace の実効カスタム起動コマンド）。
  func availableAgents(in workspace: Workspace) -> [ResolvedAgent] {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    return AgentCatalog.availableAgents(detected: agentLauncher.detectedAgents, settings: settings)
  }

  /// アクティブ workspace の新しいタブで agent を起こす（⌘⇧C・⌘⇧A パレット・タブ追加メニューの起動）。cwd は選んでいるタブの
  /// cwd（無ければ workspace の rootPath）。
  func launchAgent(_ agent: ResolvedAgent, env: [String: String]) {
    openTab(
      workspaceIndex: activeWorkspace, cwd: nil, command: AgentCatalog.startCommand(agent), env: env
    )
  }

  /// 実効の既定エージェントを `command` へ替える。アクティブ workspace の上書き層に `default-agent` があれば workspace
  /// スコープへ、無ければ global スコープへ書く（上書きのある workspace で global へ書いても実効値は変わらない）。
  /// 上書きの値が今利用できる agent かどうかは見ない。
  func setDefaultAgent(_ command: String) {
    let scope: SettingsScope =
      current.settingsOverride?[SettingKeys.defaultAgent] != nil ? .workspace : .global
    applySetting(SettingChange(SettingKeys.defaultAgent, command), scope: scope)
  }

  /// 指定 workspace の実効デフォルトエージェント。
  func resolveDefaultAgent(in workspace: Workspace) -> ResolvedAgent? {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    let available = AgentCatalog.availableAgents(
      detected: agentLauncher.detectedAgents, settings: settings)
    guard
      let command = AgentLauncher.resolveDefault(
        configured: settings[SettingKeys.defaultAgent], available: available.map(\.command))
    else { return nil }
    return available.first { $0.command == command }
  }
}
