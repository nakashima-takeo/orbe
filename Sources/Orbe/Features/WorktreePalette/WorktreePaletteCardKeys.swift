import SwiftUI

struct WorktreePaletteCardKeyCapture: ViewModifier {
  @Bindable var model: WorktreePaletteModel
  let focus: FocusState<WorktreePaletteFocus?>.Binding

  func body(content: Content) -> some View {
    content
      .focusable()
      .focusEffectDisabled()
      .focused(focus, equals: .card)
      .onKeyPress { WorktreePaletteCardKeys.handle(KeyInput($0), model: model) }
  }
}

enum WorktreePaletteCardKeys {
  static func handle(_ press: KeyInput, model: WorktreePaletteModel) -> KeyPress.Result {
    if press.key == .escape, press.isRepeat { return .handled }
    switch model.mode {
    case .list, .basePicker:
      return .ignored
    case .clean where press.key == .escape, .refresh where press.key == .escape:
      model.escape()
      return .handled
    case .clean:
      return switch model.activePane {
      case .rail: rail(press, model)
      case .list, .filter: clean(press, model)
      }
    case .refresh:
      return refresh(press, model)
    }
  }

  private static func rail(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    if let step = WorktreePaletteFieldKeys.categoryStep(press) {
      model.moveCategory(step)
      return .handled
    }
    switch press.key {
    case .upArrow: model.moveCategory(-1)
    case .downArrow: model.moveCategory(1)
    case .rightArrow: model.focusList()
    case .return where press.modifiers.isEmpty: model.focusList()
    case .tab: model.cycleTarget()
    default: break
    }
    return .handled
  }

  private static func clean(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.clean.phase {
    case .selecting: selecting(press, model)
    case .deleting: .handled
    case .failed: failed(press, model)
    }
  }

  private static func selecting(_ press: KeyInput, _ model: WorktreePaletteModel)
    -> KeyPress.Result
  {
    if let step = WorktreePaletteFieldKeys.categoryStep(press) {
      model.moveCategory(step)
      return .handled
    }
    if WorktreePaletteFieldKeys.isFirstInputToggle(press) { return .handled }
    switch press.key {
    case .upArrow: model.clean.move(-1)
    case .downArrow: model.clean.move(1)
    case .leftArrow: model.focusRail()
    case .space: model.confirmClean()
    case .return where press.modifiers.contains(.command):
      if !press.isRepeat { model.executeClean() }
    case .return:
      if !press.isRepeat { model.confirmClean() }
    case .backtab: model.cycleCleanBranch()
    case .tab: model.cycleTarget()
    case .rightArrow, KeyEquivalent("o"): break
    default: return .ignored
    }
    return .handled
  }

  private static func failed(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch press.key {
    case .upArrow: model.clean.move(-1)
    case .downArrow: model.clean.move(1)
    case .return where press.modifiers.isEmpty:
      if !press.isRepeat { model.confirmClean() }
    case .tab: model.cycleTarget()
    case KeyEquivalent("o"): model.openCleanFailure()
    default: break
    }
    return .handled
  }

  private static func refresh(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch press.key {
    case .upArrow: model.moveRefresh(-1)
    case .downArrow: model.moveRefresh(1)
    case .return:
      if !press.isRepeat { model.confirmRefresh() }
    case KeyEquivalent("r"): model.retryRefresh()
    case .tab, .backtab: break
    default: return .ignored
    }
    return .handled
  }
}
