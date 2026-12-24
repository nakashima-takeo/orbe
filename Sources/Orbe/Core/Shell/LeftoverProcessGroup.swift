import Darwin
import Foundation

/// 起動したプロセスグループの記録。グループの番号は、空になった後で無関係なプロセスに使われるので、グループにいたプロセスと組で持つ。
struct ProcessGroupRecord: Hashable, Sendable {
  /// グループの番号。先頭のプロセスの PID と同じ。
  let number: pid_t
  /// グループにいたと分かっているプロセス。このうちの 1 つでもグループに残っていれば、番号は使い回されていない。
  let members: Set<ProcessIdentity>
}

extension ProcessGroupRecord {
  /// `leader` が、自分のグループの先頭で、まだ終わっていなければ、その記録。
  init?(leader: pid_t) {
    guard let process = ProcessIdentity(leader) else { return nil }
    self.init(number: leader, members: [process])
  }

  /// 今グループにいるプロセスの記録。終わって回収を待つだけのプロセスは入らない。
  init(membersOf number: pid_t) {
    let pids = LeftoverProcessGroup.members(of: number)
    self.init(number: number, members: Set(pids.compactMap { ProcessIdentity($0) }))
  }
}

/// 起動した側が先に消えて、残ったプロセスグループ。
///
/// グループにプロセスが 1 つでも残っている間、macOS はその番号を新しいプロセスに使わない。グループの中の 1 つを、記録した側が起動したと
/// 証明できれば、残りのすべても同じものだと分かる。証明できないグループは、無関係なプロセスのことがあるので止めない。
struct LeftoverProcessGroup: Sendable {
  let record: ProcessGroupRecord
  /// 起動したときに渡した環境変数（`名前=値`）のうち、その起動にしか使われないもの。記録したプロセスがすべて終わった後の証明に使う。
  /// macOS に付属するプログラムの環境変数は読めない。
  let marker: String

  /// SIGKILL からグループが空になるまでの猶予。
  private static let reapGrace: TimeInterval = 1
  private static let pollInterval: TimeInterval = 0.02

  /// 証明できたグループを止め、残っているかもしれないグループを、渡された記録で返す。`killGrace` は、SIGTERM から SIGKILL までの
  /// 時間。最長で `killGrace` と `reapGrace` を足した間、呼び出し元のスレッドを塞ぐので、裏のスレッドから呼ぶ。
  ///
  /// 止め始めると、証明に使えるプロセスが先に終わることがある。止めている途中で呼び出し元が消えても、次に証明できるように、保存して
  /// いないプロセスがグループにあれば、シグナルを送る前と、待っている間に、`save` を呼ぶ。キーは渡された記録、値は今の記録。`save` が
  /// エラーを投げると、それより後のシグナルを送らずに、そのエラーを投げ直す。
  static func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime,
    save: ([ProcessGroupRecord: ProcessGroupRecord]) throws -> Void
  ) throws -> Set<ProcessGroupRecord> {
    var remaining = groups.map { Tracked(group: $0) }
    func refresh() throws {
      for index in remaining.indices { remaining[index].refresh() }
      remaining.removeAll(where: \.isEmpty)
      let changes = remaining.compactMap { tracked in
        tracked.unsavedRecord.map { (tracked.group.record, $0) }
      }
      guard !changes.isEmpty else { return }
      try save(Dictionary(changes) { $1 })
      for index in remaining.indices { remaining[index].markSaved() }
    }
    for (signal, grace) in [(SIGTERM, killGrace), (SIGKILL, reapGrace)] {
      try refresh()
      for index in remaining.indices { remaining[index].send(signal) }
      let deadline = clock.now() + grace
      while true {
        try refresh()
        guard remaining.contains(where: \.isProven), clock.now() < deadline else { break }
        Thread.sleep(forTimeInterval: pollInterval)
      }
    }
    return Set(remaining.map(\.group.record))
  }

  /// 止めている間のグループ。
  private struct Tracked {
    let group: LeftoverProcessGroup
    /// 証明できたときに、グループにいたプロセス。
    private var known: Set<ProcessIdentity>
    private var saved: Set<ProcessIdentity>
    private(set) var isProven = false
    private(set) var isEmpty = false

    init(group: LeftoverProcessGroup) {
      self.group = group
      known = group.record.members
      saved = known
    }

    /// 保存した後にプロセスが増えていれば、今の記録。
    var unsavedRecord: ProcessGroupRecord? {
      guard isProven, !known.isSubset(of: saved) else { return nil }
      return ProcessGroupRecord(number: group.record.number, members: known)
    }

    mutating func markSaved() { saved = known }

    mutating func refresh() {
      let members = LeftoverProcessGroup.members(of: group.record.number)
      isEmpty = members.isEmpty
      let identities = Set(members.compactMap { ProcessIdentity($0) })
      // 終わって回収を待つだけのプロセスからは、証明し直せない。
      guard !identities.isEmpty else { return }
      isProven =
        !known.isDisjoint(with: identities)
        || members.contains { LeftoverProcessGroup.environment(of: $0).contains(group.marker) }
      if isProven { known = identities }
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
struct ProcessIdentity: Hashable, Codable, Sendable {
  let pid: pid_t
  /// 1970 年からのマイクロ秒。
  let startedAt: Int64
}

extension ProcessIdentity {
  /// 終わったプロセスなら nil。
  init?(_ pid: pid_t) {
    // `proc_pidinfo` は、setuid のプログラム（`ps`・`top` など）を読めない。
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0,
      Int32(info.kp_proc.p_stat) != SZOMB
    else { return nil }
    let started = info.kp_proc.p_starttime
    self.init(
      pid: pid, startedAt: Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec))
  }
}
