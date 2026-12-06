import AppKit
import SwiftUI

/// 入力欄が受けるキー（一覧とベースを選ぶ画面）。握らないキーは焦点が入力欄から外へ逃げ、↑↓ と打鍵が
/// 効かなくなるので、⇥・⇧⇥ はどの画面でも捕捉する。矢印は単一の catch-all で ⌘ 有無を分ける
/// （bare ハンドラが ⌘↑ を食う不確実性を構造で排除する共通規約）。入力ロック中はどれも握り潰す。
/// 一覧とベースを選ぶ画面の ↵ は入力欄の確定（`submit`）が受ける。左レール・絞り込みチップの ↵ はここで消費し、
/// AppKit の `NSTextField` 確定による検索語の全選択を防ぐ（IME 変換確定の ↵ は `OrbeWindow.sendEvent` が
/// field editor へ直送するため届かない）。`⌘I` はどの画面でも捕捉し、効くのは一覧だけ。
enum WorktreePaletteFieldKeys {
  static func handle(_ press: KeyInput, model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.mode {
    case .list:
      switch model.activePane {
      case .rail: rail(press, model)
      case .filter: filter(press, model)
      case .list: list(press, model)
      }
    case .basePicker: basePicker(press, model)
    case .clean, .refresh: .ignored
    }
  }

  /// `⌘[` / `⌘]`（前／次のカテゴリ）。修飾の無い `[` `]` は文字として入力欄へ通す。
  static func categoryStep(_ press: KeyInput) -> Int? {
    guard press.modifiers == .command else { return nil }
    switch press.key {
    case KeyEquivalent("["): return -1
    case KeyEquivalent("]"): return 1
    default: return nil
    }
  }

  /// `⌘I`（Issue・PR の最初の入力を渡すかの切り替え）。
  static func isFirstInputToggle(_ press: KeyInput) -> Bool {
    press.modifiers == .command && press.key == KeyEquivalent("i")
  }

  /// 左レールの間。行に作用する操作は効かない。文字は入力欄へ通し、打った時点で一覧へ戻る（`onQueryChanged`）。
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
    case .escape: model.onDismiss()
    case .leftArrow, .backtab: break
    case .return:
      if press.modifiers.isEmpty, !press.isRepeat { model.focusList() }
    default: return .ignored
    }
    return .handled
  }

  /// 絞り込みチップの間。修飾ありの `←` `→` は裏の文字カーソルを動かさないよう握り、
  /// 文字入力は入力欄へ通して一覧へ戻す（`onQueryChanged`）。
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
    case .escape:
      model.onDismiss()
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
      // 文字があれば文字カーソルの移動に使う。
      guard model.query.isEmpty else { return .ignored }
      model.focusRail()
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
    if isFirstInputToggle(press) { return .handled }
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

/// 焦点がカード（掃除・最新化）から入力欄へ戻ったとき、キャレットを末尾に置く——打ってあった文字の続きを打つため。
/// AppKit は焦点が入った入力欄を全選択するので、焦点の反映後に field editor でキャレットを置き直す。
/// `TextField(selection:)` の束縛で宣言しないのは、入力欄が一覧とベースを選ぶ画面で中身を差し替えて使い回すため——
/// 束縛に残った選択が、差し替えた後の中身へ適用し直される。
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
