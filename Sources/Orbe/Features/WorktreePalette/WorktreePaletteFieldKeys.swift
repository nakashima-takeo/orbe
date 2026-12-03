import SwiftUI

/// 入力欄が受けるキー（一覧とベースを選ぶ画面）。握らないキーは焦点が入力欄から外へ逃げ、↑↓ と打鍵が
/// 効かなくなるので、⇥・⇧⇥ はどちらの画面でも握る。矢印は単一の catch-all で ⌘ 有無を分ける
/// （bare ハンドラが ⌘↑ を食う不確実性を構造で排除する共通規約）。入力ロック中はどれも握り潰す。
enum WorktreePaletteFieldKeys {
  static func handle(_ press: KeyInput, model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.mode {
    case .list: list(press, model)
    case .basePicker: basePicker(press, model)
    case .clean, .refresh: .ignored
    }
  }

  private static func list(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    let locked = model.isLocked
    switch press.key {
    case .upArrow, .downArrow:
      guard !locked else { return .handled }
      let direction = press.key == .upArrow ? -1 : 1
      if press.modifiers.contains(.command) { model.jump(direction) } else { model.move(direction) }
    case .tab:
      if !locked { model.cycleTarget() }
    case .backtab:
      if !locked { model.cycleBase() }
    case .escape:
      if !locked { model.onDismiss() }
    default:
      return .ignored
    }
    return .handled
  }

  private static func basePicker(_ press: KeyInput, _ model: WorktreePaletteModel)
    -> KeyPress.Result
  {
    switch press.key {
    case .upArrow: model.basePicker?.move(-1)
    case .downArrow: model.basePicker?.move(1)
    case .tab, .backtab: break
    case .escape: model.exitBasePicker()
    default: return .ignored
    }
    return .handled
  }
}
