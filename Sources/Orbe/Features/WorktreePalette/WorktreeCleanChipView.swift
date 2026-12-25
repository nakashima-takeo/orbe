import SwiftUI

struct WorktreeCleanChip: View {
  let chip: CleanChip
  @Environment(\.localization) private var l10n

  var body: some View {
    if chip.isPill {
      Text(Self.text(chip, l10n))
        .font(Font.theme.sectionLabel)
        .foregroundStyle(chip.tone.foreground)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(chip.tone.fill))
    } else {
      Text(Self.text(chip, l10n))
        .font(Font.theme.sectionLabel)
        .foregroundStyle(chip.tone.foreground)
        .lineLimit(1)
    }
  }

  static func text(_ chip: CleanChip, _ l10n: LocalizationStore) -> String {
    switch chip {
    case .uncommitted(let n):
      return l10n.plural(
        n, one: .worktreeCleanUncommittedOne, other: .worktreeCleanUncommittedOther)
    case .untracked(let n):
      return l10n.plural(n, one: .worktreeCleanUntrackedOne, other: .worktreeCleanUntrackedOther)
    case .submoduleCommits(let n):
      return l10n.plural(
        n, one: .worktreeCleanSubmoduleCommitsOne, other: .worktreeCleanSubmoduleCommitsOther)
    case .innerWorktrees(let n):
      return l10n.plural(
        n, one: .worktreeCleanInnerWorktreesOne, other: .worktreeCleanInnerWorktreesOther)
    case .inProgress(let operation):
      return l10n.format(.worktreeCleanInProgress, operation.name)
    case .prunable: return l10n.string(.worktreeCleanPrunable)
    case .mergedPR(let number, let base): return "PR #\(number) merged → \(base)"
    case .mergedInto(let branch): return "merged → \(branch)"
    case .onRemote: return l10n.string(.worktreeCleanOnRemote)
    case .remoteAhead(let n): return "remote +\(n)"
    case .unpushed: return l10n.string(.worktreeCleanUnpushed)
    case .openPR(let number): return "PR #\(number) open"
    case .gone: return "[gone]"
    case .ownCommits(let n):
      return l10n.plural(n, one: .worktreeCleanOwnCommitsOne, other: .worktreeCleanOwnCommitsOther)
    case .unverified: return l10n.string(.worktreeCleanUnverified)
    case .agentWorking: return l10n.string(.worktreeCleanAgentWorking)
    case .agentWaiting: return l10n.string(.worktreeCleanAgentWaiting)
    case .tabOpen: return l10n.string(.worktreeCleanTabOpen)
    case .unsavedDocument: return l10n.string(.worktreeCleanUnsavedDocument)
    case .usedByJob: return l10n.string(.worktreeCleanUsedByJob)
    case .locked: return "locked"
    case .mainWorktree: return "main worktree"
    }
  }
}
