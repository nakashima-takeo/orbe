import SwiftUI

/// 設定パレット「合成プレビュー」の本文ビュー。
struct HarnessPromptPreviewView: View {
  @Bindable var model: HarnessPromptPreviewModel
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      topControlRow
      statusBanners
      layerSummaryCard
      promptBodyCard
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.bar)
  }

  private var topControlRow: some View {
    HStack(spacing: Theme.Space.step) {
      roleSelector
      Spacer(minLength: 0)
      Text(
        l10n.plural(
          model.totalCharacterCount,
          one: .settingsHarnessPreviewCharCountOne,
          other: .settingsHarnessPreviewCharCountOther)
      )
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .fixedSize()
      copyButton
    }
  }

  @ViewBuilder private var roleSelector: some View {
    if model.availableRoles.isEmpty {
      Text(l10n.string(.settingsHarnessPreviewRootRole))
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
    } else {
      Menu {
        Button(l10n.string(.settingsHarnessPreviewRootRole)) {
          model.selectTarget(.root)
        }
        ForEach(model.availableRoles, id: \.identity) { role in
          Button(roleLabel(role.identity)) {
            model.selectTarget(.role(role.identity))
          }
        }
      } label: {
        Text(currentTargetLabel)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var currentTargetLabel: String {
    switch model.selectedTarget {
    case .root: l10n.string(.settingsHarnessPreviewRootRole)
    case .role(let identity): roleLabel(identity)
    }
  }

  private func roleLabel(_ identity: HarnessRoleIdentity) -> String {
    let key: L10nKey =
      identity.source == .repository
      ? .settingsHarnessPreviewRoleRepo
      : .settingsHarnessPreviewRoleUser
    return l10n.format(key, identity.name)
  }

  private var copyButton: some View {
    Button {
      model.copyFullText()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if model.copiedFeedback {
          MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
        }
        Text(
          l10n.string(
            model.copiedFeedback
              ? .settingsHarnessPreviewCopied
              : .settingsHarnessPreviewCopy))
      }
      .font(Font.theme.codeSmall)
      .foregroundStyle(model.copiedFeedback ? Color.theme.success : Color.theme.accentPrimary)
    }
    .buttonStyle(.plain)
    .fixedSize()
  }

  @ViewBuilder private var statusBanners: some View {
    if !model.preview.sharedInstructions.isConfigAvailable {
      HarnessSettingsBanner(
        style: .warning, message: l10n.string(.settingsHarnessPreviewDbUnavailable))
    }
  }

  private var layerSummaryCard: some View {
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

  private var catalogSummaryLine: some View {
    let base = l10n.format(
      .settingsHarnessPreviewCatalogSummary,
      model.preview.skillCount, model.preview.roleCount)
    let text: String =
      if case .role = model.selectedTarget {
        base + " · "
          + l10n.string(
            model.hasAppliedRoleBody
              ? .settingsHarnessPreviewRoleBodyApplied
              : .settingsHarnessPreviewRoleBodyMissing)
      } else {
        base
      }
    return Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
  }

  private var promptBodyCard: some View {
    let display = model.displayPreview
    return VStack(alignment: .leading, spacing: Theme.Space.step) {
      if display.containsHiddenCharacters {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessPreviewHiddenWarn))
      }
      VStack(alignment: .leading, spacing: Theme.Space.step) {
        Text(display.text)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        if display.truncated {
          Text(l10n.string(.settingsHarnessPreviewTruncatedNote))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.vertical, Theme.Space.beat)
      .padding(.horizontal, Theme.Space.beat)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.md)
          .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
    }
  }
}
