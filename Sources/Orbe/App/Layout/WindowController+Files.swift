import AppKit

/// エディターが頼む、ファイルとフォルダの改名とゴミ箱。開いている文書は全 workspace の全連に在りうるので、段取りはウィンドウが
/// 持つ。どちらもディスクの操作は 1 回で、失敗したらファイルも開いている文書も元のまま残る。
extension WindowController {
  private var allGroups: [TabGroup] { workspaces.flatMap(store.groups(in:)) }

  /// 改名して、できたかを返す。何が動くかと拒否するかは、ディスクの操作の前に全連へ聞く。
  func rename(_ move: PathMove) -> Bool {
    var plans: [(group: TabGroup, plan: TabGroup.MovePlan)] = []
    for group in allGroups {
      guard let plan = group.plan(move) else { return false }
      plans.append((group, plan))
    }
    guard (try? RootFiles.move(move)) != nil else { return false }
    for (group, plan) in plans { group.apply(plan, of: move) }
    return true
  }

  /// `url` の項目をゴミ箱に入れる。閉じる文書の候補は移す前に決め、閉じるかは移し終えた時点の未保存の有無で決める（待っている
  /// 間に打った字を失わない）。待つ間に連や文書を持たないのは、main の外で解放されると止まるため。
  func moveToTrash(_ url: URL) {
    let path = PathMove.itemPath(url.path)
    let opened = allGroups.reduce(into: [ObjectIdentifier: URL]()) {
      $0.merge($1.openedDocuments(in: path)) { first, _ in first }
    }
    Trash.move(URL(fileURLWithPath: path)) { [weak self] moved in
      guard moved else { return NSSound.beep() }
      for group in self?.allGroups ?? [] { group.didMoveToTrash(url, opened: opened) }
    }
  }
}
