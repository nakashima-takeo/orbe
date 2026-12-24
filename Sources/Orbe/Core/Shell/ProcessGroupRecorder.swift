import Foundation

/// 動いているプロセスグループの、保存してある記録を更新する。
///
/// 起動した側が途中で消えたとき、記録したプロセスがグループに残っていれば、起動したものだと証明できる（`LeftoverProcessGroup`）。先頭の
/// プロセスが動いている間は、起動したときの記録で足りる。保存し直すのは、止める前と、止め始めた後か先頭のプロセスが終わった後だけにする。
///
/// 保存を待つ間も `queue` を塞がない。保存する側のスレッドが `queue` を待っていても、互いに待ち合って止まることは無い。
final class ProcessGroupRecorder {
  /// 記録を保存し、続けてよければ `proceed` を 1 回呼ぶ。呼ばなければ、それより後のシグナルを送らない。`proceed` は、どのスレッドから
  /// 呼んでもよい。
  typealias Save = (ProcessGroupRecord, _ proceed: @escaping () -> Void) -> Void

  private static let pollInterval: TimeInterval = 0.02

  /// メソッドは、この上で呼ぶ。
  private let queue: DispatchQueue
  private let save: Save
  private var saved: ProcessGroupRecord
  private var isSaving = false
  private var waiting: [() -> Void] = []
  private var isFollowing = false
  private var isEnded = false

  /// `launched` は、起動したときの記録。
  init(launched: ProcessGroupRecord, queue: DispatchQueue, save: @escaping Save) {
    saved = launched
    self.queue = queue
    self.save = save
  }

  /// グループにいるプロセスを保存してから、`body` を行う。すべて保存してあれば、その場で行う。
  func saveMembers(then body: @escaping () -> Void) {
    guard !isEnded else { return }
    guard !isSaving else {
      return waiting.append { [self] in saveMembers(then: body) }
    }
    let current = ProcessGroupRecord(membersOf: saved.number)
    guard !current.members.isSubset(of: saved.members) else { return body() }
    isSaving = true
    save(current) { [self] in
      queue.async { [self] in
        saved = current
        isSaving = false
        body()
        let waiting = waiting
        self.waiting = []
        for resume in waiting { resume() }
      }
    }
  }

  /// `end` を呼ぶまで、グループにプロセスが増えるたびに保存する。何度呼んでもよい。
  func follow() {
    guard !isFollowing else { return }
    isFollowing = true
    poll()
  }

  private func poll() {
    saveMembers { [self] in
      queue.asyncAfter(deadline: .now() + Self.pollInterval) { [self] in poll() }
    }
  }

  /// 先頭のプロセスを回収する前に呼ぶ。グループの番号は、回収した後で、無関係なプロセスに使われる。
  func end() {
    isEnded = true
    waiting = []
  }
}
