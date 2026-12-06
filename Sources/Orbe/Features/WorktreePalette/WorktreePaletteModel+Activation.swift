import Foundation

/// 預かった ↵ の決め方。
enum WorktreePalettePendingActivation: Equatable {
  /// 行が決まった時点の選択で実行する（初回の一覧の待ち）。
  case selection
  /// 選んでいた作成行の名前（行が無ければ打った名前）を作る意図。作成行を出すかが決まったら、作成行が残っていれば作り、消えて同じ名前のリモート
  /// ブランチの行が現れていればそれを開き、どちらも無ければ何もしない——決まった後の一覧で選択を組み直すと、
  /// 名前の一部が一致するだけの別の行を開いてしまう。
  case create(name: String)
  /// Issue・PR の行から始める決定。行き先が決まったら、その項目で始める。
  case item(WorktreePaletteItemStart)
}

/// ↵ の決定と預かり。
extension WorktreePaletteModel {
  /// 入力を受け付けない状態（作成中／保留した ↵ の待ち）。
  var isLocked: Bool { isPreparing || hasPendingActivation }

  /// scrim で閉じさせない状態（入力ロック中／掃除の削除実行中／最新化中）。
  var isBusy: Bool { isLocked || clean.phase == .deleting || refresh?.isBusy == true }

  /// git の列挙が一度完了した（false の間はスケルトン行を出す）。
  var hasLoadedOnce: Bool { source != .loading }

  /// 作成行の名前と作成先の衝突の規則。リポジトリでなければ nil。
  var newBranchRules: WorktreeNewBranchRules? { source.repository?.rules }

  /// ↵ による決定。左レールに居れば一覧へ移り、フィルターに居れば指しているチップを切り替える。
  /// 行がまだ決まらない間（`isSettled` が偽）は ↵ を預かり、
  /// 決まった時点で実行する（`settlePendingActivation`）——開いた直後や名前を打った直後の ↵ を空振りさせない。
  func activate() {
    guard mode == .list, !isLocked else { return }
    switch activePane {
    case .rail: return focusList()
    case .filter: return toggleFocusedFilter()
    case .list: break
    }
    guard isSettled else {
      pendingActivation = .selection
      return settlePendingActivation()
    }
    activate(at: selected)
  }

  /// 行が決まっているか。決まっていないのは次の 3 つのとき。(1) 初回の一覧が届く前。(2) 作成行を出すかが決まらないまま、作成行
  /// （または行が 1 つも無い状態）を選んでいるとき。(3) 作成行を出すかが決まらないまま、入力の規則で選ばれた Issue・PR の
  /// 行を選んでいるとき（`isItemRowAwaitingCreateRow`。作成行が出れば、そちらが先に選ばれる）。
  var isSettled: Bool {
    guard hasLoadedOnce else { return false }
    guard isCreateRowUndecided else { return true }
    switch selectedItem?.action {
    case .createBranch, nil: return false
    case .open: return true
    case .startItem: return !isItemRowAwaitingCreateRow
    }
  }

  /// 選択で預かった ↵ が作る名前。選んでいる作成行の名前（タップと同じ規則）、行が無ければ打った名前。ほかの
  /// 行を選んでいれば nil（作成の意図ではない）。
  private var createIntentName: String? {
    switch selectedItem?.action {
    case .createBranch(let name): name
    case nil: query.trimmingCharacters(in: .whitespacesAndNewlines)
    case .open, .startItem: nil
    }
  }

  /// 預かりが今の入力のリモートブランチを待っている（提示時の fetch の着地待ち）。
  var isAwaitingRemoteBranches: Bool {
    guard case .create = pendingActivation else { return false }
    return newBranchRules?.remoteBranchesLanded == false
  }

  /// 預かった ↵ を、決まっていれば実行する。データの到着と有効性の答えの後に呼ぶ。Issue・PR の預かりは、組み直しの
  /// たびに今の決め方の材料で行き先を決め直す。選択で預かった ↵ は、作成行を出すかが決まらない間に、作成行を選んで
  /// いるか行が 1 つも無ければ、作成の意図に置き換える——選択のまま待つと、決まった後に入力の規則で選び直した、名前の一部が
  /// 一致するだけの行で実行される。
  func settlePendingActivation() {
    switch pendingActivation {
    case nil:
      return
    case .selection:
      if isCreateRowUndecided, let name = createIntentName {
        pendingActivation = .create(name: name)
        return
      }
      guard isSettled else { return }
      pendingActivation = nil
      guard !items.isEmpty else { return }
      activate(at: selected)
    case .create(let name):
      guard !isCreateRowUndecided else { return }
      pendingActivation = nil
      let index =
        items.firstIndex { $0.action == .createBranch(name: name) }
        ?? items.firstIndex { item in
          guard case .open(.remoteBranch(let remote, _)) = item.action else { return false }
          return GitBranch.localName(fromRemote: remote) == name
        }
      if let index { activate(at: index) }
    case .item(let start):
      guard source.repository?.planner.plan(for: start.subject) != .pending else { return }
      pendingActivation = nil
      startItem(start)
    }
  }
}
