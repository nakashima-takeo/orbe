import SwiftUI

/// 役割割り当てモデル選択面と CLI 別既定モデル選択面が共有する純粋ビルダー。
enum HarnessModelPickerRows {
  enum RowKind: Equatable {
    case banner
    case reset
    case currentCustom(String)
    case option(String)
    case createCustom(String)
    case info
  }

  struct Input {
    let query: String
    let currentModel: String?
    let options: [HarnessModelCatalogOption]
    let resetRowLabel: String
    let pickerError: String?
    let l10n: LocalizationStore
  }

  struct BuildResult {
    let kinds: [RowKind]
    let items: [PaletteModel.RowItem]
  }

  static func build(_ input: Input) -> BuildResult {
    var kinds: [RowKind] = []
    var items: [PaletteModel.RowItem] = []

    if let error = input.pickerError {
      kinds.append(.banner)
      items.append(PaletteModel.RowItem(label: error, enabled: false, failure: true))
    }

    let trimmed = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      appendEmptyQueryRows(input: input, kinds: &kinds, items: &items)
    } else {
      appendFilteredQueryRows(trimmed: trimmed, input: input, kinds: &kinds, items: &items)
    }
    return BuildResult(kinds: kinds, items: items)
  }

  /// 一致候補 → 現在カスタム指定 → 先頭解除行の優先順で初期選択位置を返す。
  static func initialSelection(currentModel: String?, rows: [RowKind]) -> Int? {
    if let currentModel {
      if let idx = rows.firstIndex(of: .option(currentModel)) {
        return idx
      }
      if let idx = rows.firstIndex(of: .currentCustom(currentModel)) {
        return idx
      }
    }
    return rows.firstIndex(of: .reset)
  }

  private static func appendEmptyQueryRows(
    input: Input,
    kinds: inout [RowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let resetPrefix = input.currentModel == nil ? "● " : "  "
    kinds.append(.reset)
    items.append(PaletteModel.RowItem(label: resetPrefix + input.resetRowLabel, chevron: false))

    if let current = input.currentModel, !input.options.contains(where: { $0.value == current }) {
      let safe = HarnessCatalogPresentation.safeDisplayName(current)
      kinds.append(.currentCustom(current))
      items.append(
        PaletteModel.RowItem(
          label: "● " + safe,
          chevron: false,
          detail: input.l10n.string(.settingsHarnessModelCustomTag)
        )
      )
    }

    for option in input.options {
      kinds.append(.option(option.value))
      items.append(makeOptionRow(option, currentModel: input.currentModel))
    }

    if input.options.isEmpty {
      kinds.append(.info)
      items.append(
        PaletteModel.RowItem(
          label: input.l10n.string(.settingsHarnessModelUnconnInfo),
          enabled: false
        )
      )
    }
  }

  private static func appendFilteredQueryRows(
    trimmed: String,
    input: Input,
    kinds: inout [RowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let isValid = HarnessCatalogIdentifier.isValidModelName(trimmed)
    if !isValid {
      let key: L10nKey =
        trimmed.unicodeScalars.count > HarnessCatalogIdentifier.maxModelScalars
        ? .settingsHarnessModelErrTooLong
        : .settingsHarnessModelErrForbidden
      kinds.append(.banner)
      items.append(
        PaletteModel.RowItem(label: input.l10n.string(key), enabled: false, failure: true)
      )
    }

    let filtered = filterOptions(input.options, query: trimmed.lowercased())
    for option in filtered {
      kinds.append(.option(option.value))
      items.append(makeOptionRow(option, currentModel: input.currentModel))
    }

    if isValid, !input.options.contains(where: { $0.value == trimmed }) {
      let safeTrimmed = HarnessCatalogPresentation.safeDisplayName(trimmed)
      kinds.append(.createCustom(trimmed))
      items.append(
        PaletteModel.RowItem(
          label: input.l10n.format(.settingsHarnessModelCreateFmt, safeTrimmed),
          chevron: false,
          createStyle: true
        )
      )
    }
  }

  private static func makeOptionRow(
    _ option: HarnessModelCatalogOption,
    currentModel: String?
  ) -> PaletteModel.RowItem {
    let prefix = option.value == currentModel ? "● " : "  "
    let detail = option.displayValue != option.displayName ? option.displayValue : nil
    return PaletteModel.RowItem(label: prefix + option.displayName, chevron: false, detail: detail)
  }

  private static func filterOptions(
    _ options: [HarnessModelCatalogOption],
    query: String
  ) -> [HarnessModelCatalogOption] {
    let matching = options.filter {
      $0.displayName.lowercased().contains(query) || $0.value.lowercased().contains(query)
    }
    let prefix = matching.filter {
      $0.displayName.lowercased().hasPrefix(query) || $0.value.lowercased().hasPrefix(query)
    }
    let rest = matching.filter {
      !$0.displayName.lowercased().hasPrefix(query) && !$0.value.lowercased().hasPrefix(query)
    }
    return prefix + rest
  }
}
