import Foundation

struct HarnessEffortListRow: Identifiable, Equatable {
  let value: String?
  let label: String
  let detail: String?
  let note: String?
  let isCurrent: Bool

  var id: String { value ?? "" }
}

struct HarnessEffortListContent: Equatable {
  enum Notice: Equatable {
    case progress(String)
    case info(String)
    case failure(String)

    var text: String {
      switch self {
      case .progress(let text), .info(let text), .failure(let text): text
      }
    }
  }

  let rows: [HarnessEffortListRow]
  let notice: Notice?
}

extension HarnessEffortListContent {
  static func defaultEffort(
    candidates: HarnessEffortCandidates?,
    saved: String?,
    cliSetting: String?,
    fetch: HarnessEffortFetchState,
    localization: LocalizationStore
  ) -> Self {
    let unset = HarnessEffortListRow(
      value: nil, label: localization.string(.harnessEffortUnset), detail: nil,
      note: cliSetting.map { localization.format(.harnessEffortCLISetting, $0) },
      isCurrent: saved == nil)
    let rows = (candidates?.options ?? []).map { option in
      HarnessEffortListRow(
        option: option,
        note: option.value == candidates?.recommended
          ? localization.string(.harnessEffortRecommended) : nil,
        isCurrent: option.value == saved)
    }
    return Self(
      rows: [unset] + rows,
      notice: notice(options: candidates?.options, fetch: fetch, localization: localization))
  }

  static func conversation(
    state: HarnessEffortTargetState,
    defaultValue: String?,
    fetch: HarnessEffortFetchState,
    localization: LocalizationStore
  ) -> Self {
    let rows = (state.options ?? []).map { option in
      let note: L10nKey? =
        switch option.value {
        case defaultValue: .harnessEffortDefault
        case state.recommended: .harnessEffortRecommended
        default: nil
        }
      return HarnessEffortListRow(
        option: option, note: note.map { localization.string($0) },
        isCurrent: option.value == state.current)
    }
    return Self(
      rows: rows,
      notice: notice(options: state.options, fetch: fetch, localization: localization))
  }

  private static func notice(
    options: [HarnessEffortOption]?,
    fetch: HarnessEffortFetchState,
    localization: LocalizationStore
  ) -> Notice? {
    if let options {
      return options.isEmpty ? .info(localization.string(.harnessEffortUnsupported)) : nil
    }
    return switch fetch {
    case .running: .progress(localization.string(.harnessEffortFetching))
    case .failed(let reason, let key): .failure(key.map(localization.string) ?? reason)
    case .finished: .info(localization.string(.harnessEffortUnavailable))
    }
  }
}

extension HarnessEffortListRow {
  fileprivate init(option: HarnessEffortOption, note: String?, isCurrent: Bool) {
    self.init(
      value: option.value, label: option.value,
      detail: HarnessTextSanitizer.sanitizeOptionalTitle(option.detail), note: note,
      isCurrent: isCurrent)
  }
}

struct HarnessEffortListSelection {
  private var selection: ModalSelection<String?>

  init(_ id: String?) { selection = ModalSelection(id) }

  var id: String? { selection.value }

  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }

  mutating func move(_ direction: Int, in rows: [HarnessEffortListRow]) {
    guard !rows.isEmpty else { return }
    guard let index = rows.firstIndex(where: { $0.id == id }) else {
      selection.value = direction < 0 ? rows.last?.id : rows.first?.id
      return
    }
    selection.value = rows[(index + direction + rows.count) % rows.count].id
  }

  mutating func jump(_ direction: Int, in rows: [HarnessEffortListRow]) {
    guard let row = direction < 0 ? rows.first : rows.last else { return }
    selection.value = row.id
  }

  mutating func hover(_ id: String) { selection.hoverSelect(id) }

  mutating func select(_ id: String?) { selection.value = id }

  mutating func restore(_ id: String?) { selection.restore(id) }

  mutating func follow(from previous: String?, to next: String?) {
    selection.follow(from: previous, to: next)
  }
}
