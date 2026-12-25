import AppKit
import SwiftUI

enum WorktreePaletteFieldKeys {
  static func handle(_ press: KeyInput, model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.mode {
    case .clean, .refresh:
      return .ignored
    case .list where press.key == .escape, .basePicker where press.key == .escape:
      if !press.isRepeat { model.escape() }
      return .handled
    case .list:
      return switch model.activePane {
      case .rail: rail(press, model)
      case .filter: filter(press, model)
      case .list: list(press, model)
      }
    case .basePicker:
      return basePicker(press, model)
    }
  }

  static func categoryStep(_ press: KeyInput) -> Int? {
    guard press.modifiers == .command else { return nil }
    switch press.key {
    case KeyEquivalent("["): return -1
    case KeyEquivalent("]"): return 1
    default: return nil
    }
  }

  static func isFirstInputToggle(_ press: KeyInput) -> Bool {
    press.modifiers == .command && press.key == KeyEquivalent("i")
  }

  private static func rail(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    if let step = categoryStep(press) {
      model.moveCategory(step)
      return .handled
    }
    if isFirstInputToggle(press) { return .handled }
    switch press.key {
    case .upArrow: model.moveCategory(-1)
    case .downArrow: model.moveCategory(1)
    case .rightArrow: model.focusList()
    case .tab: model.cycleTarget()
    case .leftArrow, .backtab: break
    case .return:
      if press.modifiers.isEmpty, !press.isRepeat { model.focusList() }
    default: return .ignored
    }
    return .handled
  }

  private static func filter(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    if let step = categoryStep(press) {
      model.moveCategory(step)
      return .handled
    }
    if isFirstInputToggle(press) { return .handled }
    switch press.key {
    case .leftArrow:
      if press.modifiers.isEmpty { model.moveFilter(-1) }
    case .rightArrow:
      if press.modifiers.isEmpty { model.moveFilter(1) }
    case .upArrow:
      break
    case .downArrow:
      if press.modifiers.contains(.command) {
        model.focusList()
        model.jump(1)
      } else if press.modifiers.isEmpty {
        model.focusList()
      }
    case .space where press.modifiers.isEmpty:
      if !press.isRepeat { model.toggleFocusedFilter() }
    case .return:
      if press.modifiers.isEmpty, !press.isRepeat { model.toggleFocusedFilter() }
    case .tab:
      model.cycleTarget()
    case .backtab:
      break
    default:
      return .ignored
    }
    return .handled
  }

  private static func list(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    let locked = model.isLocked
    if let step = categoryStep(press) {
      model.moveCategory(step)
      return .handled
    }
    if isFirstInputToggle(press) {
      model.toggleFirstInput()
      return .handled
    }
    switch press.key {
    case .upArrow, .downArrow:
      guard !locked else { return .handled }
      let direction = press.key == .upArrow ? -1 : 1
      if press.modifiers.contains(.command) { model.jump(direction) } else { model.move(direction) }
    case .leftArrow:
      guard model.query.isEmpty else { return .ignored }
      model.focusRail()
    case .tab:
      if !locked { model.cycleTarget() }
    case .backtab:
      if !locked { model.cycleBase() }
    default:
      return .ignored
    }
    return .handled
  }

  private static func basePicker(_ press: KeyInput, _ model: WorktreePaletteModel)
    -> KeyPress.Result
  {
    if isFirstInputToggle(press) { return .handled }
    switch press.key {
    case .upArrow: model.basePicker?.move(-1)
    case .downArrow: model.basePicker?.move(1)
    case .tab, .backtab: break
    default: return .ignored
    }
    return .handled
  }
}

struct WorktreePaletteFieldCaretOnReturn: NSViewRepresentable {
  let focus: WorktreePaletteFocus?

  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

  func updateNSView(_ nsView: NSView, context: Context) {
    defer { context.coordinator.last = focus }
    guard context.coordinator.last == .card, focus == .field else { return }
    (nsView.window?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator { var last: WorktreePaletteFocus? }
}
