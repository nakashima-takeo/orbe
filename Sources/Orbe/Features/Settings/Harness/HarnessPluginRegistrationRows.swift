import SwiftUI

extension HarnessPluginRows {
  enum RegistrationRowKind: Equatable {
    case errorBanner
    case remote
    case autoUpdate
    case localFolder
  }

  enum SelectionRowKind: Equatable {
    case register
    case item(String)
    case omitted
    case empty
  }

  private static let maxSelectionItems = 200

  static func buildRegistration(
    _ state: HarnessPluginRegistrationState, isAvailable: Bool, errorMessage: String?,
    l10n: LocalizationStore
  ) -> Built<RegistrationRowKind> {
    var built = Built<RegistrationRowKind>()
    let unavailable =
      isAvailable ? nil : HarnessPluginError.unavailable.message(l10n.language)
    if let message = errorMessage ?? unavailable {
      built.append(
        .errorBanner, PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }
    func append(_ kind: RegistrationRowKind, _ item: PaletteModel.RowItem) {
      if let operation = state.operation, operation.row == kind {
        built.append(kind, progressRow(operation.progress))
      } else {
        var item = item
        item.enabled = isAvailable && state.operation == nil
        item.dimmed = !item.enabled
        built.append(kind, item)
      }
    }
    append(.remote, PaletteModel.RowItem(label: l10n.string(.settingsHarnessPluginRegisterRemote)))
    append(.autoUpdate, autoUpdateRow(state.autoUpdate, l10n: l10n))
    append(
      .localFolder, PaletteModel.RowItem(label: l10n.string(.settingsHarnessPluginRegisterLocal)))
    return built
  }

  static func buildSelection(
    _ state: HarnessPluginRegistrationState, query: String, l10n: LocalizationStore
  ) -> Built<SelectionRowKind> {
    var built = Built<SelectionRowKind>()
    guard let selection = state.selection else { return built }
    let query = query.trimmingCharacters(in: .whitespaces)
    let matched = selection.choices.filter { choice in
      query.isEmpty
        || [choice.name, choice.description].compactMap(\.self).contains {
          $0.localizedCaseInsensitiveContains(query)
        }
    }
    if let operation = state.operation {
      built.append(.register, progressRow(operation.progress))
    } else {
      built.append(
        .register,
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessPluginRegisterSelected, selection.names.count),
          enabled: !selection.names.isEmpty
            && (query.isEmpty || matched.contains { $0.obstacle == nil })))
    }
    guard !matched.isEmpty else {
      built.append(
        .empty,
        PaletteModel.RowItem(label: l10n.string(.settingsHarnessPluginsNoMatch), enabled: false))
      return built
    }
    for choice in matched.prefix(maxSelectionItems) {
      built.append(
        .item(choice.name),
        choiceRow(
          choice, isSelected: selection.names.contains(choice.name),
          enabled: choice.obstacle == nil && state.operation == nil, l10n: l10n))
    }
    if matched.count > maxSelectionItems {
      built.append(
        .omitted,
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessExtOmitted, matched.count - maxSelectionItems),
          enabled: false))
    }
    return built
  }

  static func appendRegistration(
    _ plugin: HarnessRegisteredPlugin, _ input: DetailInput, into built: inout Built<DetailRowKind>
  ) {
    let l10n = input.l10n
    built.append(
      .sourceHeader, sectionHeader(l10n.string(.settingsHarnessPluginDetailSecSource)))
    if let gitHub = plugin.gitHub {
      var autoUpdate = autoUpdateRow(gitHub.autoUpdate, l10n: l10n)
      autoUpdate.enabled = input.canChangeRegistration
      autoUpdate.dimmed = !autoUpdate.enabled
      built.append(.autoUpdate, autoUpdate)
      var success: String?
      switch input.lastCheck?.result {
      case .success(let result): success = resultText(result, l10n: l10n)
      case .failure(let error):
        built.append(
          .updateFailure,
          PaletteModel.RowItem(
            label: l10n.format(.settingsHarnessPluginUpdateFailed, error.message(l10n.language)),
            enabled: false, failure: true))
      case nil: break
      }
      if let progress = input.updateProgress {
        built.append(.update, progressRow(progress))
      } else {
        built.append(
          .update,
          PaletteModel.RowItem(
            label: l10n.string(.settingsHarnessPluginUpdate), enabled: input.canChangeRegistration,
            detail: success))
      }
    }
    built.append(
      .unregister,
      PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessPluginUnregister), enabled: input.canChangeRegistration,
        leading: AnyView(MarkGlyph(kind: .trash, width: 12, color: Color.theme.textSecondary)),
        detail: plugin.gitHub == nil
          ? l10n.string(.settingsHarnessPluginUnregisterLocalNote) : nil))
  }

  static func sourceText(_ plugin: HarnessRegisteredPlugin) -> String {
    switch plugin.source {
    case .local(let path):
      return HarnessSettingsContext.abbreviateHomePath(path)
    case .gitHub(let gitHub):
      let parts = [
        gitHub.remote.displayName, gitHub.subpath, gitHub.marketplacePlugin, gitHub.ref?.shortName,
        shortCommit(gitHub.commit),
      ]
      return HarnessTextSanitizer.sanitizeApprovalIdentifier(
        HarnessExtensionSummary.joined(parts.compactMap(\.self)), limit: 1_024)
    }
  }

  private static func resultText(
    _ result: HarnessPluginUpdateResult, l10n: LocalizationStore
  ) -> String {
    l10n.format(
      result.commit == result.previousCommit
        ? .settingsHarnessPluginUpToDate : .settingsHarnessPluginUpdatedTo,
      shortCommit(result.commit))
  }

  private static func shortCommit(_ commit: String) -> String { String(commit.prefix(7)) }

  private static func autoUpdateRow(
    _ isOn: Bool, l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let title = l10n.string(.settingsHarnessPluginAutoUpdate)
    let value = enabledText(isOn, l10n: l10n)
    return PaletteModel.RowItem(
      label: title + "  " + value,
      customContent: AnyView(
        HarnessSettingsRowContent(
          title: title, meta: l10n.string(.settingsHarnessPluginAutoUpdateNote),
          trailingMeta: value)))
  }

  private static func progressRow(_ progress: HarnessPluginProgress) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: "", customContent: AnyView(HarnessPluginProgressCancelRow(progress: progress)))
  }

  private static func choiceRow(
    _ choice: HarnessMarketplaceChoice, isSelected: Bool, enabled: Bool, l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let name = safeName(choice.name)
    return PaletteModel.RowItem(
      label: name, enabled: enabled, dimmed: !enabled,
      customContent: AnyView(
        HarnessPluginChoiceRowContent(
          name: name,
          description: choice.description.map {
            HarnessTextSanitizer.sanitizeTitle($0, limit: 200)
          },
          obstacle: choice.obstacle?.message(l10n.language), isSelected: isSelected)))
  }
}

struct HarnessPluginChoiceRowContent: View {
  let name: String
  let description: String?
  let obstacle: String?
  let isSelected: Bool

  private static let minDescriptionWidth: CGFloat = 80

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      CleanCheckbox(isOn: isSelected)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Theme.Space.step) {
          nameText
          metaText(description ?? "")
            .frame(
              minWidth: 0, idealWidth: Self.minDescriptionWidth, maxWidth: .infinity,
              alignment: .leading)
          if let obstacle { metaText(obstacle).fixedSize() }
        }
        VStack(alignment: .leading, spacing: Theme.Space.hair) {
          nameText
          metaText(
            HarnessExtensionSummary.joined([obstacle, description].compactMap(\.self)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var nameText: some View {
    fontResolver.text(name, base: Theme.Typography.workspaceName)
      .font(Font.theme.workspaceName)
      .foregroundStyle(Color.theme.textPrimary)
      .lineLimit(1)
      .layoutPriority(1)
  }

  private func metaText(_ text: String) -> some View {
    fontResolver.text(text, base: Theme.Typography.meta)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
  }
}

struct HarnessPluginProgressCancelRow: View {
  let progress: HarnessPluginProgress
  @Environment(\.localization) private var l10n

  var body: some View {
    switch progress.phase {
    case .fetching(let percent):
      row(.settingsHarnessPluginFetching, fraction: percent.map { Double($0) / 100 })
    case .verifying:
      row(.settingsHarnessPluginVerifying, fraction: nil)
    }
  }

  private func row(_ key: L10nKey, fraction: Double?) -> some View {
    HarnessProgressCancelRow(
      text: l10n.string(key), fraction: fraction, isCancelling: progress.isCancelling)
  }
}
