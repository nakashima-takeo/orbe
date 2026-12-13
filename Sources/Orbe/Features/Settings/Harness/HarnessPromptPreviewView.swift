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
      Text(l10n.format(.settingsHarnessPromptPreviewCharCount, model.totalCharacterCount))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      copyButton
    }
  }

  @ViewBuilder private var roleSelector: some View {
    if model.availableRoles.isEmpty {
      Text(l10n.string(.settingsHarnessPromptPreviewRootRole))
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textPrimary)
    } else {
      Menu {
        Button(l10n.string(.settingsHarnessPromptPreviewRootRole)) {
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
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
    }
  }

  private var currentTargetLabel: String {
    switch model.selectedTarget {
    case .root: l10n.string(.settingsHarnessPromptPreviewRootRole)
    case .role(let identity): roleLabel(identity)
    }
  }

  private func roleLabel(_ identity: HarnessRoleIdentity) -> String {
    let key: L10nKey =
      identity.source == .repository
      ? .settingsHarnessPromptPreviewRoleRepo
      : .settingsHarnessPromptPreviewRoleUser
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
              ? .settingsHarnessPromptPreviewCopied
              : .settingsHarnessPromptPreviewCopy))
      }
      .font(Font.theme.codeSmall)
      .foregroundStyle(model.copiedFeedback ? Color.theme.success : Color.theme.accentPrimary)
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder private var statusBanners: some View {
    if !model.preview.sharedInstructions.isConfigAvailable {
      warningBanner(l10n.string(.settingsHarnessPreviewDbUnavailable))
    }
    if let reason = model.preview.roleUnavailableReason {
      dangerBanner(reason)
    }
  }

  private var layerSummaryCard: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(l10n.string(.settingsHarnessPromptPreviewSummaryTitle))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)

      Grid(
        alignment: .leadingFirstTextBaseline,
        horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.tick
      ) {
        summaryRow(
          label: l10n.string(.settingsHarnessPromptPreviewLayerGlobal),
          value: globalInstructionStatus)
        summaryRow(
          label: l10n.string(.settingsHarnessPromptPreviewLayerShared),
          value: sharedInstructionsSummary)
        summaryRow(
          label: l10n.string(.settingsHarnessPromptPreviewLayerRepo),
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
      return l10n.format(.settingsHarnessPromptPreviewAppliedChars, count)
    }
    return l10n.string(.settingsHarnessPromptPreviewUnset)
  }

  private var repositoryInstructionStatus: String {
    if let count = model.instructionCharCount(for: .repositoryInstruction) {
      return l10n.format(.settingsHarnessPromptPreviewAppliedChars, count)
    }
    guard let target = model.preview.repositoryTarget else {
      return l10n.string(.settingsHarnessPromptPreviewUnresolved)
    }
    if target.gitCommonDir == nil {
      return l10n.string(.settingsHarnessPromptPreviewNonGit)
    }
    return l10n.string(.settingsHarnessPromptPreviewUnset)
  }

  private var workspaceInstructionStatus: String {
    if let count = model.instructionCharCount(for: .workspaceInstruction) {
      return l10n.format(.settingsHarnessPromptPreviewAppliedChars, count)
    }
    return l10n.string(.settingsHarnessPromptPreviewUnset)
  }

  private var sharedInstructionsSummary: String {
    model.preview.sharedInstructions.entries.map { entry in
      "\(entry.file.rawValue): \(sharedEntryStatus(entry))"
    }
    .joined(separator: " / ")
  }

  private func sharedEntryStatus(_ entry: HarnessCLISharedInstructionEntry) -> String {
    if let content = entry.includedContent {
      return l10n.format(.settingsHarnessPromptPreviewAppliedChars, content.count)
    }
    if entry.policy.mode == .cliNative {
      return l10n.string(.settingsHarnessSharedModeCliNative)
    }
    switch entry.status {
    case .loaded(_, _, .trusted, _):
      return l10n.string(.settingsHarnessPromptPreviewSharedEmpty)
    case .loaded(_, _, .untrusted, _):
      return l10n.string(.settingsHarnessPreviewSharedUntrusted)
    case .invalid:
      return l10n.string(.settingsHarnessPreviewSharedInvalid)
    case .absent:
      return l10n.string(.settingsHarnessPromptPreviewSharedAbsent)
    case .repositoryUnresolved:
      return l10n.string(.settingsHarnessPromptPreviewUnresolved)
    case .skippedCliNative:
      return l10n.string(.settingsHarnessSharedModeCliNative)
    }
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
    let display = model.displayResult
    return VStack(alignment: .leading, spacing: Theme.Space.step) {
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

  private func warningBanner(_ message: String) -> some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(kind: .warning, width: 13, color: Color.theme.stateWaiting)
        .padding(.top, 1)
      Text(message)
        .font(Font.theme.bodySmall)
        .lineSpacing(3)
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.tintWaiting))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.stateWaiting.opacity(0.30), lineWidth: Theme.Stroke.hairline))
  }

  private func dangerBanner(_ message: String) -> some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(kind: .errorCircle, width: 13, color: Color.theme.danger)
        .padding(.top, 1)
      Text(message)
        .font(Font.theme.bodySmall)
        .lineSpacing(3)
        .foregroundStyle(Color.theme.danger)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.tintRed))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.danger.opacity(0.28), lineWidth: Theme.Stroke.hairline))
  }
}
