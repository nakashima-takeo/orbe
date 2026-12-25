import Foundation

extension WorktreePaletteModel {
  func setTargets(agents: [AgentLaunchOption], defaultCommand: String?) {
    let matchedDefault = defaultCommand.flatMap { cmd in agents.first { $0.command == cmd } }
    let ordered =
      if let matchedDefault {
        [matchedDefault] + agents.filter { $0 != matchedDefault }
      } else {
        agents
      }
    targets = ordered.map(WorktreePaletteTarget.agent) + [.shell]
    defaultTarget = matchedDefault.map(WorktreePaletteTarget.agent)
    selectedTargetIndex = 0
  }

  func cycleTarget() {
    guard !targets.isEmpty else { return }
    selectedTargetIndex = (selectedTargetIndex + 1) % targets.count
  }

  func chooseTarget(at index: Int) {
    guard !isLocked, targets.indices.contains(index) else { return }
    selectedTargetIndex = index
  }

  var selectedTarget: WorktreePaletteTarget? {
    targets.indices.contains(selectedTargetIndex) ? targets[selectedTargetIndex] : nil
  }

  var selectedTargetName: String { selectedTarget?.name ?? "" }

  func selectedTargetDisplayName(l10n: LocalizationStore) -> String {
    selectedTarget?.displayName(l10n: l10n) ?? ""
  }
}
