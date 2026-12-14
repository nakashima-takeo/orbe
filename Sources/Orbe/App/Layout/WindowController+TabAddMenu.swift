import AppKit

/// タブ追加メニュー（選んでいるタブの連＝同じ worktree のタブの並びの右端の「＋」から開くメニュー）の提示・起動・既定の変更と、
/// 選択が動いたときに自動で閉じる処理。
/// メニューはパレット類と同じオーバーレイ状態に載り、閉じるときは `dismissPalette()`、別オーバーレイへ差し替えるときは
/// `overlay` の更新で自動解放される。
extension WindowController {
  /// 連内「＋」。選んでいるタブがあり、オーバーレイが無いときだけ開く。開いた時点の workspace と選んでいるタブに結び付ける。
  func showTabAddMenu() {
    guard model.overlay == .none, let tab = activeTab else { return }
    let menu = TabAddMenuModel(workspaceId: current.id, tabId: tab.id)
    menu.onLaunch = { [weak self] option in
      guard let self else { return }
      self.dismissPalette()
      self.launchGUIAgent(option, env: self.agentLauncher.launchEnvironment)
    }
    menu.onShell = { [weak self] in
      self?.dismissPalette()
      self?.newTab()
    }
    menu.onResumeSession = { [weak self] in self?.showClosedAgentsPalette() }
    menu.onSetDefault = { [weak self] agent in
      self?.setDefaultAgent(agent.command)
      self?.reloadTabAddMenu()
    }
    menu.onDismiss = { [weak self] in self?.dismissPalette() }
    model.tabAddMenu = menu
    model.overlay = .tabAddMenu
    reloadTabAddMenu()
    refreshTabAddMenuClosedAgents()
    menu.focus()
    reconfirmFocusNextTick()
  }

  /// 開いているメニューの agent の行を、アクティブ workspace の GUI 起動候補と実効の既定から組み直す。
  func reloadTabAddMenu() {
    let state = resolveGUIAgentState(in: current)
    model.tabAddMenu?.setAgents(state.options, defaultCommand: state.defaultCommand)
  }

  /// `flushChrome` から呼ぶ追従（既存 coalesce に相乗り）。表示中だけ「会話を再開」行の有効状態を更新する。
  func refreshTabAddMenuClosedAgents() {
    guard model.overlay == .tabAddMenu else { return }
    model.tabAddMenu?.setCanResumeSession(!currentClosedAgentItems().isEmpty)
  }

  /// メニューが結び付いた workspace、または選んでいたタブが、今のものと違えば閉じる。選択が動きうる全経路の終端
  /// （`renderSelection`）が呼ぶ。
  func dismissTabAddMenuIfDetached() {
    guard let menu = model.tabAddMenu else { return }
    if menu.workspaceId != current.id || menu.tabId != activeTab?.id { dismissPalette() }
  }
}
