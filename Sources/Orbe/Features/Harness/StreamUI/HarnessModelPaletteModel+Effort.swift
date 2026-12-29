import Foundation

extension HarnessModelPaletteModel {
  func defaultEffort(of row: HarnessModelPopoverRow) -> HarnessDefaultEffort? {
    row.candidateModel.flatMap { target.efforts?.current(kind: row.kind, model: $0) }
  }

  var canOpenEfforts: Bool {
    effortEditor == nil && !isSubmitting && selectedRow.flatMap(defaultEffort(of:)) != nil
  }

  func openEfforts() {
    guard canOpenEfforts, let source = target.efforts, let row = selectedRow,
      let model = row.candidateModel
    else { return }
    let editor = HarnessDefaultEffortEditor(
      kind: row.kind, model: model, source: source, localization: localization)
    effortSelection = HarnessEffortListSelection(
      editor.content.rows.first(where: \.isCurrent)?.id)
    effortEditor = editor
    focus()
  }

  func tapEfforts(of rowId: String) {
    guard !isSubmitting else { return }
    selection.value = rowId
    openEfforts()
  }

  func closeEfforts() {
    guard effortEditor != nil else { return }
    effortEditor = nil
    modality = .keyboard
    focus()
  }

  func tapEffort(_ id: String) {
    effortSelection.select(id)
    saveEffort()
  }

  func saveEffort() {
    guard let effortEditor,
      let row = effortEditor.content.rows.first(where: { $0.id == effortSelection.id })
    else { return }
    if effortEditor.save(row.value) { closeEfforts() }
  }

  private var selectedRow: HarnessModelPopoverRow? {
    content.rows.first { $0.id == selectedId }
  }
}
