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
  }

  let rows: [HarnessEffortListRow]
  let notice: Notice?
}

enum HarnessEffortFetchState: Equatable {
  case running
  case failed(String)
  case finished
}

extension HarnessEffortListContent {
  static func defaultEffort(
    candidates: HarnessEffortCandidates?,
    saved: String?,
    cliSetting: String?,
    fetch: HarnessEffortFetchState,
    localization: LocalizationStore
  ) -> Self {
    var options = candidates?.options ?? []
    if let saved, options.option(saved) == nil {
      options.append(HarnessEffortOption(value: saved, detail: nil))
    }
    let unset = HarnessEffortListRow(
      value: nil, label: localization.string(.harnessEffortUnset), detail: nil,
      note: cliSetting.map { localization.format(.harnessEffortCLISetting, $0) },
      isCurrent: saved == nil)
    let rows = options.map { option in
      HarnessEffortListRow(
        option: option,
        note: option.value == candidates?.recommended
          ? localization.string(.harnessEffortRecommended) : nil,
        isCurrent: option.value == saved)
    }
    return Self(
      rows: [unset] + rows,
      notice: notice(candidates: candidates, fetch: fetch, localization: localization))
  }

  private static func notice(
    candidates: HarnessEffortCandidates?,
    fetch: HarnessEffortFetchState,
    localization: LocalizationStore
  ) -> Notice? {
    if let candidates {
      return candidates.options.isEmpty
        ? .info(localization.string(.harnessEffortUnsupported)) : nil
    }
    return switch fetch {
    case .running: .progress(localization.string(.harnessEffortFetching))
    case .failed(let reason): .failure(reason)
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
}
