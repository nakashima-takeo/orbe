import Foundation

extension WorktreePaletteModel {
  var basePicker: WorktreeBasePickerModel? {
    if case .basePicker(let model)? = subscreen { return model }
    return nil
  }

  var selectedBaseChoice: WorktreeBaseChoice? {
    let role = selectedBaseRole ?? WorktreeBaseChoices.initialRole(in: baseChoices)
    return baseChoices.first { $0.role == role }
  }

  var selectedBaseName: String? {
    selectedBaseChoice?.base == nil ? nil : selectedBaseChoice?.name
  }

  var isCreateRowSelected: Bool { selectedItem?.isCreate == true }

  func cycleBase() {
    guard !isLocked, activePane == .list, showsBaseChoices, let current = selectedBaseChoice,
      let index = baseChoices.firstIndex(of: current)
    else { return }
    selectedBaseRole = baseChoices[(index + 1) % baseChoices.count].role
  }

  func enterBasePicker(forRowAt index: Int) {
    guard !isLocked, items.indices.contains(index), items[index].isCreate else { return }
    select(index)
    enterBasePicker()
  }

  func pickBase(_ name: String) {
    pickedBase = name
    selectedBaseRole = baseChoices.first { $0.name == name }?.role
  }

  func confirmBasePick(at index: Int) {
    guard let picker = basePicker, picker.items.indices.contains(index) else { return }
    picker.selected = index
    confirmBasePick()
  }

  func submit() {
    switch mode {
    case .list: activate()
    case .basePicker: confirmBasePick()
    case .clean, .refresh: break
    }
  }

  var isCreateRowUndecided: Bool {
    if case .undecided = queryKind { return true }
    return false
  }

  func enterBasePicker() {
    enter(.basePicker(WorktreeBasePickerModel(candidates: source.repository?.baseCandidates ?? [])))
  }

  func exitBasePicker() {
    guard basePicker != nil else { return }
    leaveSubscreen()
  }

  func confirmBasePick() {
    guard let name = basePicker?.selectedItem?.name else { return }
    pickBase(name)
    exitBasePicker()
  }
}
