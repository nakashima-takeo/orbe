import Foundation

/// タブ追加メニューの表示状態と入力の意味。メニューは、選んでいるタブの連（同じ worktree のタブの並び）の右端の「＋」から
/// 開く。行は「既定の agent → ほかの agent（固定順）→ shell」。開いた時点の workspace とタブの id を持ち、
/// `WindowController` はそのどちらかが今と違えば閉じる。描画は `TabAddMenuLayer`。
@Observable final class TabAddMenuModel {
  enum Row: Equatable {
    case agent(AgentLaunchOption)
    case shell
  }

  /// 開いた時点の workspace の id。
  let workspaceId: UUID
  /// 開いた時点で選んでいたタブの id。
  let tabId: Int
  /// 起動できる agent（既定が先頭）。
  private(set) var agents: [AgentLaunchOption] = []
  /// 実効の既定 agent の command。未確定または agent が無ければ nil。
  private(set) var defaultCommand: String?
  /// 選んでいる行（`rows` の位置）。ハイライトされる行は常にこの 1 つ。
  var selected = 0
  /// focus トリガ。`WindowController` が進め、`TabAddMenuLayer` が監視して first responder を確定する。
  var focusToken = 0
  var onLaunch: (AgentLaunchOption) -> Void = { _ in }
  var onShell: () -> Void = {}
  var onSetDefault: (AgentLaunchOption) -> Void = { _ in }
  var onDismiss: () -> Void = {}

  init(workspaceId: UUID, tabId: Int) {
    self.workspaceId = workspaceId
    self.tabId = tabId
  }

  var rows: [Row] { agents.map(Row.agent) + [.shell] }

  func isDefault(_ agent: AgentLaunchOption) -> Bool { agent.command == defaultCommand }

  /// 起動できる agent と実効の既定を入れ直し、既定を先頭へ並べ、選択を先頭へ戻す。
  func setAgents(_ available: [AgentLaunchOption], defaultCommand: String?) {
    self.defaultCommand = defaultCommand
    agents = available.filter(isDefault) + available.filter { !isDefault($0) }
    selected = 0
  }

  func focus() { focusToken &+= 1 }

  /// 選択を上下へ動かす。端では反対側へ回る。
  func move(_ direction: Int) {
    let count = rows.count
    selected = ((selected + direction) % count + count) % count
  }

  /// ↵。選んでいる行を起動する。
  func activate() { activate(at: selected) }

  /// 行のクリック。選択をその行へ移してから起動する。
  func activate(at index: Int) {
    let rows = rows
    guard rows.indices.contains(index) else { return }
    selected = index
    switch rows[index] {
    case .agent(let agent): onLaunch(agent)
    case .shell: onShell()
    }
  }
}
