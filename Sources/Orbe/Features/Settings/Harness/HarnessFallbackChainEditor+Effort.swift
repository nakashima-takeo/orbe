import Observation
import SwiftUI

@MainActor
extension HarnessFallbackChainEditor {
  @MainActor
  final class EffortList {
    let target: HarnessFallbackCandidateKey
    let pickerMode: HarnessFallbackPickerRows.Mode
    let editor: HarnessDefaultEffortEditor
    var rows: [HarnessEffortListRow?] = []
    var pendingSelection: String?

    init(
      target: HarnessFallbackCandidateKey,
      pickerMode: HarnessFallbackPickerRows.Mode,
      editor: HarnessDefaultEffortEditor
    ) {
      self.target = target
      self.pickerMode = pickerMode
      self.editor = editor
      pendingSelection = editor.content.rows.first(where: \.isCurrent)?.id
    }

    func rowId(at index: Int) -> String? {
      rows.indices.contains(index) ? rows[index]?.id : nil
    }
  }

  var efforts: HarnessDefaultEffortSource? {
    context.modelProbeStore.map { probeStore in
      HarnessDefaultEffortSource(
        configStore: context.configStore, probeStore: probeStore,
        folder: { [folder = context.folder] in folder },
        probeSource: { [host, id = context.workspaceId] kind in
          let command = host.effectiveWorkspaceSettings[
            SettingKeys.harnessAdapterCommand(for: kind)]
          return probeStore.probeSourceProvider(kind, command, id)
        })
    }
  }

  func savedEffort(of candidate: HarnessFallbackCandidate) -> String? {
    guard
      case .saved(let value) = efforts?.current(kind: candidate.kind, model: candidate.model)
    else { return nil }
    return value
  }

  func openEfforts(at index: Int) -> Bool {
    guard case .picker(let mode) = activeSubView, pickerKinds.indices.contains(index) else {
      return false
    }
    switch (pickerKinds[index], mode) {
    case (.option(let candidate), _):
      return openEfforts(of: candidate.key)
    case (.current, .replace(let position)):
      let chain = storedChain
      return chain.indices.contains(position) && openEfforts(of: chain[position].key)
    case (.current, .add), (.header, _), (.info, _), (.fetch, _), (.create, _):
      return false
    }
  }

  func openEfforts(of target: HarnessFallbackCandidateKey) -> Bool {
    guard case .picker(let mode) = activeSubView, let efforts,
      efforts.current(kind: target.kind, model: target.model) != nil
    else { return false }
    pickerError = nil
    let list = EffortList(
      target: target, pickerMode: mode,
      editor: HarnessDefaultEffortEditor(
        kind: target.kind, model: target.model, source: efforts,
        localization: host.localization))
    activeSubView = .efforts(list)
    observe(list)
    host.requestRebuild(refocus: true)
    return true
  }

  func closeEfforts(_ list: EffortList) {
    activeSubView = .picker(list.pickerMode)
    pendingPickerSelection = .candidate(list.target)
    host.requestRebuild(refocus: true)
  }

  func saveEffort(at index: Int, in list: EffortList) {
    guard list.rows.indices.contains(index), let row = list.rows[index] else { return }
    if list.editor.save(row.value) {
      closeEfforts(list)
      return
    }
    if !context.configStore.isAvailable, let message = list.editor.saveError {
      leaveForBrokenDatabase(message)
    }
    host.requestRebuild(refocus: true)
  }

  func renderEfforts(_ list: EffortList, into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    let target = HarnessModelPairParts.modelPair(kind: list.target.kind, model: list.target.model)
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.breadcrumb = "‹ " + target.plainText
    palette.breadcrumbContent = AnyView(HarnessEffortCrumbView(target: target))
    palette.headerPills = []
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessFallbackEffortHint)

    let selection = list.pendingSelection ?? list.rowId(at: host.selectedIndex)
    list.pendingSelection = nil
    let content = list.editor.content
    var items = [
      PaletteModel.RowItem(
        label: l10n.string(.harnessEffortDefaultHeading), enabled: false, sectionHeader: true)
    ]
    if let error = list.editor.saveError {
      items.append(PaletteModel.RowItem(label: error, enabled: false, failure: true))
    }
    list.rows = items.map { _ in nil } + content.rows
    items += content.rows.map { row in
      PaletteModel.RowItem(
        label: row.label, customContent: AnyView(HarnessEffortPickerRowView(row: row)))
    }
    if let notice = content.notice {
      items.append(
        PaletteModel.RowItem(
          label: notice.text, enabled: false,
          customContent: AnyView(HarnessEffortNoticeContent(notice: notice))))
    }
    palette.rows = items
    return selection.flatMap { id in list.rows.firstIndex { $0?.id == id } }
  }

  private func observe(_ list: EffortList) {
    withObservationTracking {
      _ = list.editor.content
    } onChange: { [weak self, weak list] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, let list, self.isObserving,
            case .efforts(let active) = self.activeSubView, active === list
          else { return }
          self.host.requestRebuild(refocus: false)
          self.observe(list)
        }
      }
    }
  }
}

private struct HarnessEffortPickerRowView: View {
  let row: HarnessEffortListRow
  @Environment(\.paletteRowSelected) private var isSelected

  var body: some View {
    HarnessEffortRowContent(row: row, isSelected: isSelected)
  }
}

private struct HarnessEffortCrumbView: View {
  let target: HarnessModelPairParts

  var body: some View {
    HStack(spacing: 0) {
      Text(verbatim: "‹ ")
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.textPrimary)
      HarnessModelPairView(
        parts: target, font: Theme.Typography.harnessPickerCrumbMono,
        modelColor: Color.theme.textPrimary, cliColor: Color.theme.harnessTextSubtle)
    }
  }
}
