import Foundation

/// 最新化画面の出入りと、画面で意味の変わるキーの処理の仕方。掃除と同じく、画面ごとの分岐は View に置かず名前付き
/// メソッドが `refresh.phase` を見て自分で処理する。
extension WorktreePaletteModel {
  /// 最新化画面の状態。最新化画面が重なっていなければ nil。
  var refresh: WorktreePaletteRefreshModel? {
    if case .refresh(let model)? = subscreen { return model }
    return nil
  }

  /// 最新化画面へ入る。Enter の解決経路が「fast-forward できる遅れ（upstream より遅れていて分岐していない）」を返したときだけ呼ばれる（判定は provider）。
  /// 画面はブランチの事実（遅れと相対日時）だけから組む——どの行から入ったかに依らない。入った決定の最初の入力の元は
  /// 画面が持ち越し、2 択の決着で使う。
  func enterRefresh(
    sync: WorktreeBranchSync, relativeDate: String,
    firstInput: WorktreePaletteFirstInput.Subject? = nil
  ) {
    enter(
      .refresh(
        WorktreePaletteRefreshModel(sync: sync, relativeDate: relativeDate, firstInput: firstInput))
    )
  }

  /// 最新化画面の esc。選択・失敗では一覧へ戻る（カーソルは入った行のまま）。busy は無反応。
  func exitRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    leaveSubscreen()
  }

  /// 作成の失敗を処理する唯一の経路（一覧の Enter・そのまま作成・最新化後の作成が共に通る）。
  /// 理由はフッタに赤で出し、最新化画面に居たなら一覧へ戻す——fast-forward は済んでいるので画面に残す事実が無い。
  func failPreparation(_ message: String) {
    isPreparing = false
    errorMessage = message
    if refresh != nil { leaveSubscreen() }
  }

  /// 最新化画面の ↑↓。キー移動なので一覧と同じくモダリティを `.keyboard` へ戻し、実マウス移動があるまで
  /// ホバーに選択を奪わせない（一覧は `selected` の setter が戻す。ここは選択が `refresh` 側にあるので明示する）。
  func moveRefresh(_ direction: Int) {
    inputModality = .keyboard
    refresh?.move(direction)
  }

  /// 最新化画面のホバー追従。ガード条件は一覧の `hoverSelect` と同じ入力モダリティ（実マウス移動後だけ効く）。
  /// 決定は走らず、busy では動かない。
  func hoverRefresh(_ choice: WorktreePaletteStaleChoice) {
    guard inputModality == .pointer else { return }
    refresh?.choose(choice)
  }

  /// 最新化画面の ⏎。カーソルの行を実行する。busy は無反応。
  func confirmRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    switch refresh.choice {
    case .refreshed:
      startRefresh()
    case .asIs:
      refresh.beginCreating()
      onSettleStale(.asIs, refresh.sync)
    }
  }

  /// 最新化画面の行タップ＝決定。一覧の行タップと同じく、選択移動と実行が一体で走る。busy は無反応。
  func confirmRefresh(_ choice: WorktreePaletteStaleChoice) {
    guard let refresh, !refresh.isBusy else { return }
    refresh.choose(choice)
    confirmRefresh()
  }

  /// 「最新化して作成」を撃つ唯一の経路（⏎・行 0 のタップ・`r` が共に通る）。busy は無反応。
  func startRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    refresh.beginUpdating()
    onSettleStale(.refreshed, refresh.sync)
  }

  /// 最新化画面の `r`。失敗画面でだけ効く。
  func retryRefresh() {
    guard refresh?.failure != nil else { return }
    startRefresh()
  }
}
