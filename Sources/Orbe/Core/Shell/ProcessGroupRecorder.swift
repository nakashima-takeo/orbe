import Darwin
import Foundation

/// 動いているプロセスグループの記録（`ProcessGroupRecord`）を、先頭のプロセスを回収するまで更新し続ける。
///
/// 起動した側が消えたとき、最後の更新より後に始まったプロセスだけが残ると、記録からは、自分のものだと証明できない。先頭のプロセスが
/// 子を残して終わることの多い時点——シグナルを送る直前と、先頭のプロセスが終わった後——では、次の定期の更新を待たずに `update` を呼ぶ。
///
/// どのメソッドも、先頭のプロセスを回収するのと同じ `queue` の上で、回収する前に呼ぶ。回収した後の時刻を書くと、番号を使い回した無関係な
/// プロセスまで、自分のものだと証明してしまう。
final class ProcessGroupRecorder {
  private static let interval: TimeInterval = 1

  private let record: ProcessGroupRecord
  private let queue: DispatchQueue
  private let clock: TimerClock
  private var cancelUpdate: (@Sendable () -> Void)?

  /// グループを起動した後、コマンドを動かす前に呼ぶ。記録を作れなければ、エラーを投げる。
  init(_ record: ProcessGroupRecord, queue: DispatchQueue, clock: TimerClock) throws(POSIXError) {
    self.record = record
    self.queue = queue
    self.clock = clock
    try record.create()
    scheduleUpdate()
  }

  func update() { record.update(to: mach_absolute_time()) }

  private func scheduleUpdate() {
    cancelUpdate = clock.schedule(clock.now() + Self.interval, queue) { [weak self] in
      guard let self else { return }
      update()
      scheduleUpdate()
    }
  }

  /// 更新をやめて、記録を消す。
  func end() {
    cancelUpdate?()
    cancelUpdate = nil
    record.remove()
  }
}
