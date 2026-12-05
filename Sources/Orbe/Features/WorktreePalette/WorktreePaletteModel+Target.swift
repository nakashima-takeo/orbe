import Foundation

/// ⇥ で巡回する起動先（検出した agent と shell）の選択。
extension WorktreePaletteModel {
  /// 利用可能 agent から巡回対象を組む。既定の agent を先頭に、残りの agent を順に、shell を末尾に並べる。既定が
  /// 一覧に無ければ先頭を既定とする。初期選択は先頭。
  func setTargets(agents: [ResolvedAgent], defaultCommand: String?) {
    let defaultAgent = agents.first { $0.command == defaultCommand } ?? agents.first
    let rest = agents.filter { $0 != defaultAgent }
    targets = ((defaultAgent.map { [$0] } ?? []) + rest).map(WorktreePaletteTarget.agent) + [.shell]
    selectedTargetIndex = 0
  }

  /// 既定の agent（印を付ける起動先）。agent が 1 つも無ければ nil。
  var defaultTarget: WorktreePaletteTarget? {
    guard case .agent = targets.first else { return nil }
    return targets.first
  }

  /// ⇥ で選択起動先を巡回する。
  func cycleTarget() {
    guard !targets.isEmpty else { return }
    selectedTargetIndex = (selectedTargetIndex + 1) % targets.count
  }

  /// 起動先のボタンのクリック。
  func chooseTarget(at index: Int) {
    guard !isLocked, targets.indices.contains(index) else { return }
    selectedTargetIndex = index
  }

  /// 選択中の起動先（targets が空なら nil）。
  var selectedTarget: WorktreePaletteTarget? {
    targets.indices.contains(selectedTargetIndex) ? targets[selectedTargetIndex] : nil
  }

  /// フッターに出す起動先名。
  var selectedTargetName: String { selectedTarget?.name ?? "" }
}
