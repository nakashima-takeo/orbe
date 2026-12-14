import SwiftUI

/// カードのコンテナを常設の first responder 候補にして掃除・最新化のキーを捕捉する祖先 modifier。
/// 一覧とベースを選ぶ画面では焦点がヘッダの入力欄にあり、キーは子の `TextField` が消費するので
/// ここへは届かない（`space` が絞り込み入力に打てなくならない）。キーの判断は `WorktreePaletteCardKeys` が持つ。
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

/// カードが受けるキー（掃除・最新化）。矢印・↵ を単一の catch-all で ⌘ 有無ごとに分ける（bare ハンドラが
/// ⌘↑ を横取りする不確実性を構造で排除する共通規約）。⇥ は効かない画面でも捕捉する——捕捉しないとフォーカスがカードのコンテナから
/// 抜けて以後のキーが全部効かなくなる。busy 中の処理は各メソッドが持つ。
enum WorktreePaletteCardKeys {
  static func handle(_ press: KeyInput, model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.mode {
    case .list, .basePicker: .ignored
    case .clean:
      switch model.activePane {
      case .rail: rail(press, model)
      case .list, .filter: clean(press, model)
      }
    case .refresh: refresh(press, model)
    }
  }

  /// 掃除で左レールの間。行に作用する操作は効かず、文字も受けない（掃除では検索欄を使わない）。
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
    case .escape: model.onDismiss()
    default: break
    }
    return .handled
  }

  private static func clean(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch model.clean.phase {
    case .selecting: selecting(press, model)
    case .deleting: deleting(press, model)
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
      // 押し続けた ⌘↵ のリピートで、選び直す前に次の削除を始めない。
      if !press.isRepeat { model.executeClean() }
    case .return:
      // 左レールの ↵ で一覧へ移った後も押し続けたリピートで、チェックを切り替え続けない。
      if !press.isRepeat { model.confirmClean() }
    case .backtab: model.cycleCleanBranch()
    case .tab: model.cycleTarget()
    case .escape: model.exitOrCancelClean()
    case .rightArrow, KeyEquivalent("o"): break
    default: return .ignored
    }
    return .handled
  }

  /// 削除中は残りを止める esc だけが効く。
  private static func deleting(_ press: KeyInput, _ model: WorktreePaletteModel)
    -> KeyPress.Result
  {
    if press.key == .escape { model.exitOrCancelClean() }
    return .handled
  }

  private static func failed(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch press.key {
    case .upArrow: model.clean.move(-1)
    case .downArrow: model.clean.move(1)
    case .return where press.modifiers.isEmpty:
      // 押し続けた ↵ のリピートで、失敗の詳細を読む前に再試行を重ねない。
      if !press.isRepeat { model.confirmClean() }
    case .tab: model.cycleTarget()
    case KeyEquivalent("o"): model.openCleanFailure()
    case .escape: model.exitOrCancelClean()
    default: break
    }
    return .handled
  }

  private static func refresh(_ press: KeyInput, _ model: WorktreePaletteModel) -> KeyPress.Result {
    switch press.key {
    case .upArrow: model.moveRefresh(-1)
    case .downArrow: model.moveRefresh(1)
    case .return:
      // 一覧の ↵ を押し続けたリピートで、確認画面を見ないまま「最新化して作成」を決めない。
      if !press.isRepeat { model.confirmRefresh() }
    case KeyEquivalent("r"): model.retryRefresh()
    case .escape: model.exitRefresh()
    case .tab, .backtab: break
    default: return .ignored
    }
    return .handled
  }
}
