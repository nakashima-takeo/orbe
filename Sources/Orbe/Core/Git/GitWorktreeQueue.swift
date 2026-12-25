import Foundation

/// 同じリポジトリの worktree の作成と削除を、頼まれた順に 1 つずつ行う列。違うリポジトリの間では並走する。
///
/// 作成・削除の途中の worktree の管理フォルダを、同時に走る別の作成・削除が読むと、git は失敗する。
///
/// メインスレッドで使う。止める手だけは、どのスレッドから止めてもよい。
enum GitWorktreeQueue {
  /// 共有 git dir ごとの番。先頭が今の番。
  private static var turns: [String: [Turn]] = [:]

  /// 番が来たら `body` を呼ぶ。`body` は、終わったら渡された閉包を必ず 1 回呼ぶ。
  ///
  /// 待っている間に `handle` で止めると、番を待たずに `body` を呼ぶ。`body` の中の git は、すべて `handle` の下で走らせる
  /// （止めた手の git は起きずに返るので、番の外でも worktree に触れない）。
  static func enter(
    _ commonDir: String, handle: GitRunner.Handle,
    body: @escaping (_ leave: @escaping () -> Void) -> Void
  ) {
    let turn = Turn(
      repository: GitWorktreeRoot.normalizedPath(commonDir), handle: handle, body: body)
    guard handle.attach(turn) else { return body {} }
    turns[turn.repository, default: []].append(turn)
    if turns[turn.repository]?.count == 1 { begin(turn) }
  }

  private static func begin(_ turn: Turn) {
    turn.handle.detach(turn)
    turn.body { leave(turn.repository) }
  }

  private static func leave(_ repository: String) {
    turns[repository]?.removeFirst()
    if let next = turns[repository]?.first { begin(next) } else { turns[repository] = nil }
  }

  private static func withdraw(_ turn: Turn) {
    guard let index = turns[turn.repository]?.firstIndex(where: { $0 === turn }), index > 0
    else { return }
    turns[turn.repository]?.remove(at: index)
    turn.handle.detach(turn)
    turn.body {}
  }

  private final class Turn: GitCancellable {
    let repository: String
    let handle: GitRunner.Handle
    let body: (@escaping () -> Void) -> Void

    init(
      repository: String, handle: GitRunner.Handle, body: @escaping (@escaping () -> Void) -> Void
    ) {
      self.repository = repository
      self.handle = handle
      self.body = body
    }

    func cancel() { DispatchQueue.main.async { GitWorktreeQueue.withdraw(self) } }
  }
}
