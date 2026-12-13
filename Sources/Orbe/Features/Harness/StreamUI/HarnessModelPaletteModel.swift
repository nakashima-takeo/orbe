import SwiftUI

/// ハーネス親セッションのモデル切替パレット（`PaletteOverlay` / `PaletteCard` 基盤）。
/// 現行候補キャッシュの絞り込み選択に専念し、排他ブロック時は理由案内＋行無効化、実行時拒否時はエラー行を表示する。
@MainActor
@Observable
final class HarnessModelPaletteModel {
  struct Snapshot: Equatable {
    let kind: HarnessAgentKind
    let currentModel: String?
    let choice: HarnessModelChoice?
    let blocker: HarnessModelSwitchBlocker?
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
  private var optionRowStartIndex = 0
  private var hasPlacedInitialSelection = false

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
    render.onQueryChange = { [weak self] in self?.rebuild(preserveAnchor: true) }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onEscape = { [weak self] in self?.onDismiss?() }

    rebuild(preserveAnchor: false)
  }

  func focus() { render.focus() }

  func update(snapshot next: Snapshot) {
    snapshot = next
    render.breadcrumb = "model · \(next.kind.rawValue)"
    rebuild(preserveAnchor: true)
  }

  func setError(_ message: String?) {
    lastError = message
    rebuild(preserveAnchor: true)
  }

  func activate() {
    guard !isSubmitting, snapshot.blocker == nil else { return }
    let optionIndex = render.selected - optionRowStartIndex
    guard filteredOptions.indices.contains(optionIndex) else { return }
    let target = filteredOptions[optionIndex]
    let current = snapshot.currentModel ?? snapshot.choice?.currentValue
    if target.value == current {
      onDismiss?()
      return
    }
    guard let submit = onSubmitModel else { return }
    isSubmitting = true
    lastError = nil
    rebuild(preserveAnchor: true)
    Task { @MainActor [weak self] in
      let result = await submit(target.value)
      guard let self else { return }
      self.isSubmitting = false
      switch result {
      case .switched:
        self.onDismiss?()
      case .rejected(let reason):
        self.lastError = reason
        self.rebuild(preserveAnchor: true)
      }
    }
  }

  private func rebuild(preserveAnchor: Bool) {
    let anchorValue = currentSelectedOptionValue(if: preserveAnchor)
    let effectiveBlocker: HarnessModelSwitchBlocker? = isSubmitting ? .switching : snapshot.blocker
    render.caption = effectiveBlocker.map(blockerCaption(for:)) ?? ""

    let allOptions = snapshot.choice?.options ?? []
    let query = render.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    filteredOptions = Self.filterOptions(allOptions, query: query)

    var rows: [PaletteModel.RowItem] = []
    if let err = lastError, !err.isEmpty {
      rows.append(.init(label: err, chevron: false, enabled: false, failure: true))
    }
    optionRowStartIndex = rows.count

    let activeModel = snapshot.currentModel ?? snapshot.choice?.currentValue
    if allOptions.isEmpty {
      rows.append(
        .init(
          label: localization.string(.harnessModelPaletteEmpty), chevron: false, enabled: false))
    } else if filteredOptions.isEmpty {
      rows.append(
        .init(
          label: localization.string(.harnessModelPaletteNoMatch), chevron: false, enabled: false))
    } else {
      for option in filteredOptions {
        let isCurrent = option.value == activeModel
        let prefix = isCurrent ? "● " : "  "
        let detail = option.name != option.value ? option.value : nil
        rows.append(
          .init(
            label: prefix + option.name,
            chevron: false,
            enabled: effectiveBlocker == nil,
            detail: detail
          )
        )
      }
    }

    render.rows = rows
    placeSelection(rows: rows, activeModel: activeModel, anchorValue: anchorValue)
  }

  private func placeSelection(
    rows: [PaletteModel.RowItem],
    activeModel: String?,
    anchorValue: String?
  ) {
    if !hasPlacedInitialSelection {
      hasPlacedInitialSelection = true
      if let activeModel,
        let idx = filteredOptions.firstIndex(where: { $0.value == activeModel }),
        rows.indices.contains(optionRowStartIndex + idx),
        rows[optionRowStartIndex + idx].enabled
      {
        render.place(optionRowStartIndex + idx)
        return
      }
      render.place(rows.firstIndex(where: \.enabled) ?? 0)
      return
    }
    if let anchorValue,
      let idx = filteredOptions.firstIndex(where: { $0.value == anchorValue }),
      rows.indices.contains(optionRowStartIndex + idx),
      rows[optionRowStartIndex + idx].enabled
    {
      render.restoreSelection(optionRowStartIndex + idx)
      return
    }
    if let firstEnabled = rows.firstIndex(where: \.enabled) {
      render.place(firstEnabled)
    } else {
      render.clampSelection()
    }
  }

  private func currentSelectedOptionValue(if enabled: Bool) -> String? {
    guard enabled else { return nil }
    let idx = render.selected - optionRowStartIndex
    guard filteredOptions.indices.contains(idx) else { return nil }
    return filteredOptions[idx].value
  }

  private func blockerCaption(for blocker: HarnessModelSwitchBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessModelBlockerClosing)
    case .switching: localization.string(.harnessModelBlockerSwitching)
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
