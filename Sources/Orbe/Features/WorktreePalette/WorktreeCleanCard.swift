import SwiftUI

struct WorktreeCleanList: View {
  @Bindable var model: WorktreeCleanModel
  var listFocused = true
  var onSelectFailure: (String) -> Void = { _ in }
  var onRetryFailure: (String) -> Void = { _ in }
  var onOpenFailure: (String) -> Void = { _ in }
  @Environment(\.localization) private var l10n

  private struct Section {
    let group: CleanGroup
    let key: L10nKey
    var warn = false
  }

  private static let sections: [Section] = [
    Section(group: .safe, key: .worktreeCleanSectionSafe),
    Section(group: .caution, key: .worktreeCleanSectionCaution, warn: true),
    Section(group: .inUse, key: .worktreeCleanSectionInUse),
  ]

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if model.phase == .selecting {
            selection
          } else {
            run
          }
        }
        .padding(6)
      }
      .scrollIndicators(.automatic)
      .onChange(of: model.scrollTargetID, initial: true) {
        guard let id = model.scrollTargetID else { return }
        proxy.scrollTo(id)
      }
    }
  }

  @ViewBuilder private var selection: some View {
    if model.rows.isEmpty && model.classificationPending {
      ForEach(Array(WorktreePaletteSkeletonRow.widths.enumerated()), id: \.offset) { _, width in
        WorktreePaletteSkeletonRow(barWidth: width)
      }
    } else {
      let visible = Self.sections.filter { section in
        model.rows.contains { $0.group == section.group }
      }
      ForEach(Array(visible.enumerated()), id: \.element.group) { index, section in
        sectionLabel(section.key, warn: section.warn, first: index == 0)
        ForEach(model.rows.filter { $0.group == section.group }) { row in
          WorktreeCleanRow(model: model, row: row, listFocused: listFocused)
        }
      }
    }
  }

  @ViewBuilder private var run: some View {
    if let run = model.run {
      ForEach(Array(run.requests.enumerated()), id: \.element.path) { index, request in
        WorktreeCleanRunRow(
          request: request, state: run.states[index],
          cursor: model.phase == .failed && model.failureTargetPath == request.path,
          showsActions: model.phase == .failed,
          onSelect: { onSelectFailure(request.path) },
          onRetry: { onRetryFailure(request.path) },
          onOpen: { onOpenFailure(request.path) })
      }
    }
  }

  private func sectionLabel(_ key: L10nKey, warn: Bool, first: Bool) -> some View {
    Text(l10n.string(key).uppercased())
      .font(Font.theme.sectionLabel)
      .tracking(Theme.Typography.trackingLabel)
      .foregroundStyle(warn ? Color.theme.stateWaiting : Color.theme.textMuted)
      .padding(.top, first ? 3 : 7)
      .padding(.horizontal, 10)
      .padding(.bottom, 3)
  }
}

struct WorktreeCleanFooterCenter: View {
  @Bindable var model: WorktreeCleanModel
  @Environment(\.localization) private var l10n

  var body: some View {
    switch model.phase {
    case .selecting:
      Text(l10n.string(.worktreeCleanSelectHint))
        .foregroundStyle(Color.theme.textMuted)
    case .deleting:
      Text(
        l10n.format(.worktreeCleanProgress, model.settledCount, model.totalCount) + " · "
          + l10n.string(.worktreeCleanIrreversibleNote) + " · "
          + l10n.string(.worktreeCleanCollapsedNote)
      )
      .foregroundStyle(Color.theme.textMuted)
    case .failed:
      Text(l10n.format(.worktreeCleanTally, model.doneCount, model.failedCount))
        .foregroundStyle(CleanTone.danger.foreground)
    }
  }

  static func executeLabel(model: WorktreeCleanModel, l10n: LocalizationStore) -> String {
    let worktrees = l10n.plural(
      model.selectedCount, one: .worktreeCleanExecuteWorktreesOne,
      other: .worktreeCleanExecuteWorktreesOther)
    guard model.branchDeleteCount > 0 else {
      return l10n.format(.worktreeCleanExecute, worktrees)
    }
    let branches = l10n.plural(
      model.branchDeleteCount, one: .worktreeCleanExecuteBranchesOne,
      other: .worktreeCleanExecuteBranchesOther)
    return l10n.format(.worktreeCleanExecuteWithBranches, worktrees, branches)
  }
}

struct WorktreeCleanPreview: View {
  @Bindable var model: WorktreeCleanModel
  var onChooseBranch: (CleanBranchChoice) -> Void = { _ in }
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    if let row = model.cursorRow {
      let chips = row.chips + row.overflowNotes
      WorktreePalettePreviewFrame {
        HStack(spacing: 7) {
          (fontResolver.text(row.name, base: Theme.Typography.chrome)
            .foregroundStyle(Color.theme.textPrimary)
            + Text(" · ").foregroundStyle(Color.theme.textMuted)
            + fontResolver.text(row.meta, base: Theme.Typography.chrome)
            .foregroundStyle(Color.theme.textMuted))
            .font(Font.theme.chrome)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: Theme.Space.step)
          HStack(spacing: 5) {
            ForEach(chips) { WorktreeCleanChip(chip: $0) }
          }
          .accessibilityElement(children: .combine)
          .help(chipText(chips))
          .layoutPriority(1)
        }
        if !row.lossNotes.isEmpty {
          Text(l10n.format(.worktreeCleanLossNote, chipText(row.lossNotes)))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.stateWaiting)
            .lineLimit(2)
        }
        if model.canChooseBranch(row), let branch = row.branch {
          branchChoice(row, branch)
        }
      }
    }
  }

  private func chipText(_ chips: [CleanChip]) -> String {
    chips.map { WorktreeCleanChip.text($0, l10n) }.joined(separator: " · ")
  }

  private func branchChoice(_ row: CleanRow, _ branch: String) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.format(.worktreeCleanBranchLabel, branch))
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.middle)
      segment(.worktreeCleanBranchKeep, choice: .keep, row: row)
      segment(.worktreeCleanBranchDelete, choice: .delete, row: row)
      Text("⇧⇥")
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      Spacer(minLength: 0)
    }
    .font(Font.theme.meta)
    .padding(.top, 4)
    .overlay(alignment: .top) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private func segment(_ key: L10nKey, choice: CleanBranchChoice, row: CleanRow) -> some View {
    CleanCapsuleButton(text: l10n.string(key), active: model.branchChoice(of: row) == choice) {
      onChooseBranch(choice)
    }
  }
}
