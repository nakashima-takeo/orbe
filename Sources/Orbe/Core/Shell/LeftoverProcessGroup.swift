import Darwin
import Foundation

/// 起動したプロセスグループの記録。グループの番号は、空になった後で無関係なプロセスに使われるので、先頭のプロセスの開始時刻と
/// 組で持つ。
struct ProcessGroupRecord: Hashable, Sendable {
  /// グループの番号。先頭のプロセスの PID と同じ。
  let number: pid_t
  /// 先頭のプロセスの開始時刻。1970 年からのマイクロ秒。
  let startedAt: Int64
}

extension ProcessGroupRecord {
  /// `leader` が、自分のグループの先頭で、まだ終わっていなければ、その記録。
  init?(leader: pid_t) {
    guard let process = ProcessIdentity(leader) else { return nil }
    self.init(number: leader, startedAt: process.startedAt)
  }
}

/// 起動した側が先に消えて、残ったプロセスグループ。
///
/// グループにプロセスが 1 つでも残っている間、macOS はその番号を新しいプロセスに使わない。グループの中の 1 つを、記録した側が起動したと
/// 証明できれば、残りのすべても同じものだと分かる。証明できないグループは、無関係なプロセスのことがあるので止めない。
struct LeftoverProcessGroup: Sendable {
  let record: ProcessGroupRecord
  /// 起動したときに渡した環境変数（`名前=値`）のうち、その起動のほかに使われないもの。先頭のプロセスが終わった後の証明に使う。
  /// macOS に付属するプログラムの環境変数は読めない。
  let marker: String

  /// SIGKILL からグループが空になるまでの猶予。
  private static let reapGrace: TimeInterval = 1
  private static let pollInterval: TimeInterval = 0.02

  /// 証明できたグループを止め、残っているかもしれないグループを返す。`killGrace` は、SIGTERM から SIGKILL までの時間。最長で
  /// `killGrace` と `reapGrace` を足した間、呼び出し元のスレッドを塞ぐので、裏のスレッドから呼ぶ。
  static func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime
  ) -> Set<ProcessGroupRecord> {
    var remaining = groups.map { Tracked(group: $0) }
    for (signal, grace) in [(SIGTERM, killGrace), (SIGKILL, reapGrace)] {
      for index in remaining.indices { remaining[index].send(signal) }
      let deadline = clock.now() + grace
      while true {
        for index in remaining.indices { remaining[index].refresh() }
        remaining.removeAll(where: \.isEmpty)
        guard remaining.contains(where: \.isProven), clock.now() < deadline else { break }
        Thread.sleep(forTimeInterval: pollInterval)
      }
    }
    return Set(remaining.map(\.group.record))
  }

  private func isProven(by members: [pid_t]) -> Bool {
    ProcessIdentity(record.number)?.startedAt == record.startedAt
      || members.contains { Self.environment(of: $0).contains(marker) }
  }

  /// 止めている間のグループ。止め始めると、証明に使ったプロセスが先に消えることがあるので、同じグループだと分かっているプロセスを覚えておく。
  private struct Tracked {
    let group: LeftoverProcessGroup
    private var known: Set<ProcessIdentity> = []
    private(set) var isEmpty = false

    var isProven: Bool { !known.isEmpty }

    init(group: LeftoverProcessGroup) {
      self.group = group
      refresh()
    }

    mutating func refresh() {
      let members = LeftoverProcessGroup.members(of: group.record.number)
      isEmpty = members.isEmpty
      let identities = Set(members.compactMap(ProcessIdentity.init))
      // 終わって回収を待つだけのプロセスからは、証明し直せない。
      guard !identities.isEmpty else { return }
      if known.isDisjoint(with: identities), !group.isProven(by: members) {
        known = []
      } else {
        known = identities
      }
    }

    mutating func send(_ signal: Int32) {
      refresh()
      if isProven { killpg(group.record.number, signal) }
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

/// 1 つのプロセス。番号は使い回されるので、開始時刻と組で比べる。
private struct ProcessIdentity: Hashable {
  let pid: pid_t
  let startedAt: Int64

  /// 終わったプロセスなら nil。
  init?(_ pid: pid_t) {
    // `proc_pidinfo` は、setuid のプログラム（`ps`・`top` など）を読めない。
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0,
      Int32(info.kp_proc.p_stat) != SZOMB
    else { return nil }
    self.pid = pid
    let started = info.kp_proc.p_starttime
    startedAt = Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec)
  }
}
