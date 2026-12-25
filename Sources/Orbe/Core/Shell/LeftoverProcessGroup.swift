import Darwin
import Foundation

/// 起動した側が先に消えて、残ったプロセスグループ。
///
/// 番号は、グループが空になった後で無関係なプロセスに使われる。グループの中の 1 つを、記録した側が起動したと証明できれば、残りのすべても同じものだと
/// 分かる。証明できないグループは、無関係なプロセスのことがあるので止めない。
struct LeftoverProcessGroup: Hashable, Sendable {
  /// グループの番号。先頭のプロセスの PID と同じ。
  let number: pid_t
  let record: ProcessGroupRecord
  /// 起動したときに渡した環境変数（`名前=値`）のうち、その起動にしか使われないもの。記録した時刻より後に始まったプロセスの証明に使う。
  /// macOS に付属するプログラムの環境変数は読めない。
  let marker: String

  /// SIGKILL からグループが空になるまでの猶予。
  private static let reapGrace: TimeInterval = 1
  private static let pollInterval: TimeInterval = 0.02

  /// 証明できたグループを止め、残っているかもしれないグループを返す。空のグループの記録は消す。記録の無いグループは、片付いているので調べない。
  /// `killGrace` は、SIGTERM から SIGKILL までの時間。最長で `killGrace` と `reapGrace` を足した間、呼び出し元のスレッドを塞ぐので、
  /// 裏のスレッドから呼ぶ。
  ///
  /// 止め始めると、証明に使えるプロセスが先に終わることがある。止めている途中で呼び出し元が消えても、次に証明できるように、証明できる
  /// たびに記録を更新する。
  static func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime
  ) -> Set<LeftoverProcessGroup> {
    var remaining = groups.filter(\.record.exists).map { Tracked(group: $0) }
    func refresh() {
      for index in remaining.indices { remaining[index].refresh() }
      for tracked in remaining where tracked.isEmpty { tracked.group.record.remove() }
      remaining.removeAll(where: \.isEmpty)
    }
    for (signal, grace) in [(SIGTERM, killGrace), (SIGKILL, reapGrace)] {
      for index in remaining.indices { remaining[index].send(signal) }
      let deadline = clock.now() + grace
      while true {
        refresh()
        guard remaining.contains(where: \.isProven), clock.now() < deadline else { break }
        Thread.sleep(forTimeInterval: pollInterval)
      }
    }
    return Set(remaining.map(\.group))
  }

  /// 止めている間のグループ。
  private struct Tracked {
    let group: LeftoverProcessGroup
    /// グループの番号が、記録した側のものだったと分かっている、最後の時刻。
    private var ownedAt: UInt64?
    private(set) var isProven = false
    private(set) var isEmpty = false

    init(group: LeftoverProcessGroup) {
      self.group = group
      ownedAt = group.record.time
    }

    mutating func refresh() {
      // グループを調べ終えた後に時刻を取ると、それより前にグループが空になって、番号が使い回されていることがある。
      let now = mach_absolute_time()
      isProven = LeftoverProcessGroup.members(of: group.number).contains(where: isOwned)
      // 一覧を取った後に回収されたプロセスからは、証明できない。空になったかは、一覧を取り直して決める。
      isEmpty = !isProven && LeftoverProcessGroup.members(of: group.number).isEmpty
      guard isProven else { return }
      ownedAt = now
      group.record.update(to: now)
    }

    private func isOwned(_ pid: pid_t) -> Bool {
      if let ownedAt, let started = LeftoverProcessGroup.startTime(of: pid), started <= ownedAt {
        return true
      }
      return LeftoverProcessGroup.environment(of: pid).contains(group.marker)
    }

    mutating func send(_ signal: Int32) {
      refresh()
      if isProven { killpg(group.number, signal) }
    }
  }

  static func members(of group: pid_t) -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: 256)
    while true {
      let size = Int32(pids.count * MemoryLayout<pid_t>.size)
      let count = Int(proc_listpgrppids(group, &pids, size))
      guard count >= pids.count else { return pids.prefix(max(0, count)).filter { $0 > 0 } }
      pids = [pid_t](repeating: 0, count: pids.count * 2)
    }
  }

  /// プロセスが始まった時刻（`mach_absolute_time`）。`exec` しても変わらない。ほかの利用者の権限で動いているプロセスなら nil。
  private static func startTime(of pid: pid_t) -> UInt64? {
    var usage = rusage_info_v0()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
      }
    }
    return result == 0 ? usage.ri_proc_start_abstime : nil
  }

  /// プロセスが起動したときの環境変数。読めなければ空。
  private static func environment(of pid: pid_t) -> [String] {
    var name = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
    var buffer = [UInt8](repeating: 0, count: size)
    let header = MemoryLayout<Int32>.size
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > header else { return [] }
    let argumentCount = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    // 引数の数、実行ファイルのパス、詰め物の NUL、引数、環境変数の順に並ぶ。
    return buffer[header..<size].split(separator: 0, omittingEmptySubsequences: false)
      .dropFirst().drop(while: \.isEmpty).dropFirst(argumentCount)
      .compactMap { String(bytes: $0, encoding: .utf8) }
  }
}
