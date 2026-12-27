import SwiftUI

struct HarnessPromptPreviewSummaryCard: View {
  let model: HarnessPromptPreviewModel
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(l10n.string(.settingsHarnessPreviewSummaryTitle))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)

      Grid(
        alignment: .leadingFirstTextBaseline,
        horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.tick
      ) {
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerGlobal),
          value: globalInstructionStatus)
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerShared),
          value: sharedInstructionsSummary)
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerRepo),
          value: repositoryInstructionStatus)
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerWorkspace),
          value: workspaceInstructionStatus)
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerOrbe),
          value: repositoryExtensionsStatus)
        summaryRow(
          label: l10n.string(.settingsHarnessPreviewLayerModelPriority),
          value: modelPriorityStatus)
      }

      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
        .padding(.vertical, Theme.Space.hair)

      catalogSummaryLine
    }
    .padding(.vertical, Theme.Space.beat)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private func summaryRow(label: String, value: String) -> some View {
    GridRow {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      Text(value)
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var globalInstructionStatus: String {
    if let count = model.instructionCharCount(for: .globalInstruction) {
      return appliedCharLabel(count)
    }
    return l10n.string(.settingsHarnessPreviewUnset)
  }

  private var repositoryInstructionStatus: String {
    if let count = model.instructionCharCount(for: .repositoryInstruction) {
      return appliedCharLabel(count)
    }
    guard let target = model.preview.repositoryTarget else {
      return l10n.string(.settingsHarnessPreviewUnresolved)
    }
    if target.gitCommonDir == nil {
      return l10n.string(.settingsHarnessPreviewNonGit)
    }
    return l10n.string(.settingsHarnessPreviewUnset)
  }

  private var workspaceInstructionStatus: String {
    if let count = model.instructionCharCount(for: .workspaceInstruction) {
      return appliedCharLabel(count)
    }
    return l10n.string(.settingsHarnessPreviewUnset)
  }

  private var sharedInstructionsSummary: String {
    model.preview.sharedInstructions.entries.map { entry in
      "\(entry.file.rawValue): \(sharedEntryStatus(entry))"
    }
    .joined(separator: " / ")
  }

  private func sharedEntryStatus(_ entry: HarnessCLISharedInstructionEntry) -> String {
    if let content = entry.includedContent {
      return appliedCharLabel(content.count)
    }
    if entry.policy.mode == .cliNative {
      return l10n.string(.settingsHarnessSharedModeCliNative)
    }
    switch entry.status {
    case .loaded(_, _, .trusted, _):
      return l10n.string(.settingsHarnessPreviewSharedEmpty)
    case .loaded(_, _, .untrusted, _):
      return l10n.string(.settingsHarnessPreviewSharedUntrusted)
    case .invalid:
      return l10n.string(.settingsHarnessPreviewSharedInvalid)
    case .absent:
      return l10n.string(.settingsHarnessPreviewSharedAbsent)
    case .repositoryUnresolved:
      return l10n.string(.settingsHarnessPreviewUnresolved)
    case .skippedCliNative:
      return l10n.string(.settingsHarnessSharedModeCliNative)
    }
  }

  private func appliedCharLabel(_ count: Int) -> String {
    l10n.plural(
      count, one: .settingsHarnessPreviewAppliedOne, other: .settingsHarnessPreviewAppliedOther)
  }

  private var repositoryExtensionsStatus: String {
    switch model.repositoryExtensionsState {
    case .unresolved: l10n.string(.settingsHarnessPreviewUnresolved)
    case .databaseUnavailable: l10n.string(.settingsHarnessPreviewOrbeDbUnavailable)
    case .trustedAsWorkspace, .trusted: l10n.string(.settingsHarnessExtTrusted)
    case .untrusted: l10n.string(.settingsHarnessPreviewOrbeUntrusted)
    }
  }

  private var modelPriorityStatus: String {
    let count = model.preview.modelPriorityNoteCount
    guard count > 0 else { return l10n.string(.settingsHarnessPreviewUnset) }
    return l10n.plural(
      count, one: .settingsHarnessPreviewModelNotesOne,
      other: .settingsHarnessPreviewModelNotesOther)
  }

  private var catalogSummaryLine: some View {
    var parts = [
      l10n.format(
        .settingsHarnessPreviewCatalogSummary, model.preview.skillCount, model.preview.agentCount)
    ]
    if case .agent = model.selectedTarget {
      parts.append(
        l10n.string(
          model.hasAppliedAgentBody
            ? .settingsHarnessPreviewAgentBodyApplied : .settingsHarnessPreviewAgentBodyMissing))
    }
    if model.hasIncompleteCatalog {
      parts.append(l10n.string(.settingsHarnessPreviewPartiallyLoaded))
    }
    return Text(HarnessExtensionSummary.joined(parts))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
  }
}
