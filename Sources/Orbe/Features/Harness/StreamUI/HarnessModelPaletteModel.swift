import SwiftUI

/// ハーネス親セッションのモデル切替パレット（`PaletteOverlay` / `PaletteCard` 基盤）。
/// 親セッションのライブ候補の絞り込み選択に専念し、排他ブロック時は理由案内＋行無効化、実行時拒否時はエラー行を表示する。
@MainActor
@Observable
final class HarnessModelPaletteModel {
  struct Snapshot: Equatable {
    let kind: HarnessAgentKind
    let currentModel: String?
    let choice: HarnessModelChoice?
    let blocker: HarnessModelSwitchBlocker?
  }

  private enum RowEntry {
    case failure
    case empty
    case noMatch
    case option(HarnessACPSelectOption)

    var option: HarnessACPSelectOption? {
      if case .option(let option) = self { return option }
      return nil
    }
  }

  private enum RebuildMode {
    case initial
    case queryChange
    case preserveAnchor
  }

  let workspaceId: UUID
  let tabId: Int
  let render = PaletteModel()

  var onSubmitModel: ((String) async -> HarnessSetModelResult)?
  var onDismiss: (() -> Void)?

  private let localization: LocalizationStore
  private var snapshot: Snapshot
  private var isSubmitting = false
  private(set) var lastError: String?
  private(set) var filteredOptions: [HarnessACPSelectOption] = []
  private var rowEntries: [RowEntry] = []

  init(
    workspaceId: UUID,
    tabId: Int,
    snapshot: Snapshot,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.snapshot = snapshot
    self.localization = localization

    render.breadcrumb = "model · \(snapshot.kind.rawValue)"
    render.headerPills = [PaletteModel.HeaderPill(label: "/model")]
    render.fieldVisible = true
    render.fieldIsFilter = false
    render.placeholder = localization.string(.harnessModelPalettePlaceholder)
    render.surface = .popup
    render.scrimStrength = .normal
    render.hintKeys = [
      PaletteModel.HintKey(key: "↵", label: localization.string(.harnessModelPaletteHintSwitch)),
      PaletteModel.HintKey(key: "↑↓", label: localization.string(.harnessModelPaletteHintSelect)),
      PaletteModel.HintKey(key: "esc", label: localization.string(.harnessModelPaletteHintClose)),
    ]

    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] index in
      guard let self, self.render.rows.indices.contains(index), self.render.rows[index].enabled
      else { return }
      self.render.selected = index
      self.activate()
    }
    render.onQueryChange = { [weak self] in self?.rebuild(mode: .queryChange) }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onEscape = { [weak self] in self?.onDismiss?() }

    rebuild(mode: .initial)
  }

  func focus() { render.focus() }

  func update(snapshot next: Snapshot) {
    guard snapshot != next else { return }
    snapshot = next
    render.breadcrumb = "model · \(next.kind.rawValue)"
    rebuild(mode: .preserveAnchor)
  }

  func setError(_ message: String?) {
    if let message, !message.isEmpty {
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        message, fallback: localization.string(.harnessModelPaletteErrorFallback))
    } else {
      lastError = nil
    }
    rebuild(mode: .preserveAnchor)
  }

  func activate() {
    guard !isSubmitting, snapshot.blocker == nil else { return }
    guard rowEntries.indices.contains(render.selected),
      let target = rowEntries[render.selected].option
    else { return }
    if target.value == snapshot.currentModel {
      onDismiss?()
      return
    }
    guard let submit = onSubmitModel else { return }
    isSubmitting = true
    lastError = nil
    rebuild(mode: .preserveAnchor)
    Task { @MainActor [weak self] in
      let result = await submit(target.value)
      guard let self else { return }
      self.isSubmitting = false
      switch result {
      case .switched:
        self.onDismiss?()
      case .rejected(let reason):
        self.lastError = HarnessTextSanitizer.sanitizeErrorMessage(
          reason, fallback: self.localization.string(.harnessModelPaletteErrorFallback))
        self.rebuild(mode: .preserveAnchor)
      }
    }
  }

  private func rebuild(mode: RebuildMode) {
    let anchorValue = mode == .preserveAnchor ? currentSelectedOptionValue : nil
    let effectiveBlocker: HarnessModelSwitchBlocker? = isSubmitting ? .switching : snapshot.blocker
    render.caption = effectiveBlocker.map(blockerCaption(for:)) ?? ""

    let allOptions = snapshot.choice?.options ?? []
    let query = render.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    filteredOptions = Self.filterOptions(allOptions, query: query)

    var rows: [PaletteModel.RowItem] = []
    var entries: [RowEntry] = []
    if let err = lastError, !err.isEmpty {
      rows.append(.init(label: err, chevron: false, enabled: false, failure: true))
      entries.append(.failure)
    }

    let activeModel = snapshot.currentModel
    if allOptions.isEmpty {
      rows.append(
        .init(
          label: localization.string(.harnessModelPaletteEmpty), chevron: false, enabled: false))
      entries.append(.empty)
    } else if filteredOptions.isEmpty {
      rows.append(
        .init(
          label: localization.string(.harnessModelPaletteNoMatch), chevron: false, enabled: false))
      entries.append(.noMatch)
    } else {
      for option in filteredOptions {
        rows.append(
          makeOptionRow(option, activeModel: activeModel, enabled: effectiveBlocker == nil))
        entries.append(.option(option))
      }
    }

    rowEntries = entries
    render.rows = rows
    placeSelection(mode: mode, activeModel: activeModel, anchorValue: anchorValue)
  }

  private func makeOptionRow(
    _ option: HarnessACPSelectOption,
    activeModel: String?,
    enabled: Bool
  ) -> PaletteModel.RowItem {
    let prefix = option.value == activeModel ? "● " : "  "
    let safeName = HarnessTextSanitizer.sanitizeOptionalTitle(option.name) ?? ""
    let safeValue = HarnessTextSanitizer.sanitizeOptionalTitle(option.value)
    let displayName = safeName.isEmpty ? (safeValue ?? "") : safeName
    let detail = (safeValue != nil && safeValue != displayName) ? safeValue : nil
    return PaletteModel.RowItem(
      label: prefix + displayName,
      chevron: false,
      enabled: enabled,
      detail: detail
    )
  }

  private func placeSelection(
    mode: RebuildMode,
    activeModel: String?,
    anchorValue: String?
  ) {
    switch mode {
    case .initial:
      if let activeModel,
        let idx = rowEntries.firstIndex(where: { $0.option?.value == activeModel })
      {
        render.place(idx)
        return
      }
      render.place(firstOptionRowIndex ?? 0)
    case .queryChange:
      if let firstEnabled = render.rows.firstIndex(where: \.enabled) {
        render.place(firstEnabled)
      } else {
        render.place(firstOptionRowIndex ?? 0)
      }
    case .preserveAnchor:
      if let anchorValue,
        let idx = rowEntries.firstIndex(where: { $0.option?.value == anchorValue })
      {
        render.restoreSelection(idx)
        return
      }
      if let firstEnabled = render.rows.firstIndex(where: \.enabled) {
        render.place(firstEnabled)
      } else if let firstOption = firstOptionRowIndex {
        render.place(firstOption)
      } else {
        render.clampSelection()
      }
    }
  }

  private var firstOptionRowIndex: Int? {
    rowEntries.firstIndex { $0.option != nil }
  }

  private var currentSelectedOptionValue: String? {
    guard rowEntries.indices.contains(render.selected) else { return nil }
    return rowEntries[render.selected].option?.value
  }

  private func blockerCaption(for blocker: HarnessModelSwitchBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessModelBlockerClosing)
    case .switching: localization.string(.harnessModelBlockerSwitching)
    case .approvalPolicySwitching: localization.string(.harnessModelBlockerApprovalSwitching)
    case .notReady: localization.string(.harnessModelBlockerNotReady)
    case .turnActive: localization.string(.harnessModelBlockerTurnActive)
    }
  }

  private static func filterOptions(
    _ options: [HarnessACPSelectOption],
    query: String
  ) -> [HarnessACPSelectOption] {
    guard !query.isEmpty else { return options }
    let matching = options.filter {
      $0.name.lowercased().contains(query) || $0.value.lowercased().contains(query)
    }
    let prefix = matching.filter {
      $0.name.lowercased().hasPrefix(query) || $0.value.lowercased().hasPrefix(query)
    }
    let rest = matching.filter {
      !$0.name.lowercased().hasPrefix(query) && !$0.value.lowercased().hasPrefix(query)
    }
    return prefix + rest
  }
}
