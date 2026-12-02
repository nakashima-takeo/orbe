/// エディターの画面——Changes（作業ツリーの変更）・PR（今のブランチの PR）・Files（開いている文書）。連のセッションが
/// 選んだ画面を持ち、本体と左の列の中身は画面で決まる。rawValue は永続の値。上のバー（`EditorScreenSwitch`）の並びと
/// 同じ順に宣言する（循環のキーはこの順で回る）。
enum EditorScreen: String, CaseIterable {
  case changes
  case pullRequest
  case files

  /// 並びの隣の画面（`forward` なら後ろ、でなければ前）。端からは反対の端へ回る。
  func neighbor(forward: Bool) -> EditorScreen {
    let all = Self.allCases
    let index = all.firstIndex(of: self) ?? 0
    return all[(index + (forward ? 1 : all.count - 1)) % all.count]
  }
}
