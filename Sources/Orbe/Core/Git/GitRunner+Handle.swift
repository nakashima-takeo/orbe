import Foundation

extension GitRunner {
  /// 実行を止める手。どのスレッドから何度呼んでもよい。止めると、走っている実行は SIGTERM で切り、
  /// まだ起こしていない実行（この手を渡した後続の段も含む）は起こさずに「止めた」で返る。worktree の作成と削除の順番を
  /// 待っているときも、待つのをやめて「止めた」で返る。
  final class Handle: @unchecked Sendable {
    /// 止められる人が見ているか。見ている手で走る実行は無出力で打ち切らない——hook・filter・署名・ネットの沈黙は
    /// 「何も起きていない」ことを意味せず、止めるのは人に任せる。見ていない手（既定）は `idleTimeout` で打ち切る。
    let isAttended: Bool
    private let lock = NSLock()
    private var cancelled = false
    private var attached: [ObjectIdentifier: any GitCancellable] = [:]

    init(attended: Bool = false) {
      isAttended = attended
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
      let targets = lock.withLock {
        cancelled = true
        return Array(attached.values)
      }
      for target in targets { target.cancel() }
    }

    /// 止める対象を手に結ぶ。既に止めていれば結ばずに false。
    func attach(_ target: any GitCancellable) -> Bool {
      lock.withLock {
        guard !cancelled else { return false }
        attached[ObjectIdentifier(target)] = target
        return true
      }
    }

    func detach(_ target: any GitCancellable) {
      _ = lock.withLock { attached.removeValue(forKey: ObjectIdentifier(target)) }
    }
  }
}

/// `GitRunner.Handle` で止められるもの。`cancel` は、どのスレッドからも呼ばれる。
protocol GitCancellable: AnyObject {
  func cancel()
}
