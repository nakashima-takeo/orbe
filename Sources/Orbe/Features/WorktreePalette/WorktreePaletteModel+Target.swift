import Foundation

/// ⇥ で巡回する起動先（検出した agent と shell）の選択。
extension WorktreePaletteModel {
  /// 利用可能候補から巡回対象を組む。既定の候補を先頭に、残りを順に、shell を末尾に並べる。既定が
  /// 一覧に無ければ先頭を既定とする。初期選択は先頭。
  func setTargets(
    agents: [AgentLaunchOption], defaultCommand: String?, showDefaultBadge: Bool = true
  ) {
    showsDefaultTargetBadge = showDefaultBadge
    let defaultAgent = agents.first { $0.command == defaultCommand } ?? agents.first
    let rest = agents.filter { $0 != defaultAgent }
    targets = ((defaultAgent.map { [$0] } ?? []) + rest).map(WorktreePaletteTarget.agent) + [.shell]
    selectedTargetIndex = 0
  }

  /// 既定の agent（印を付ける起動先）。初回検出待ちまたは agent が無ければ nil。
  var defaultTarget: WorktreePaletteTarget? {
    guard showsDefaultTargetBadge, case .agent = targets.first else { return nil }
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

  /// フッターに出す起動先の識別名。
  var selectedTargetName: String { selectedTarget?.name ?? "" }

  /// フッターに出すローカライズ済み起動先名。
  func selectedTargetDisplayName(l10n: LocalizationStore) -> String {
    selectedTarget?.displayName(l10n: l10n) ?? ""
  }
}
