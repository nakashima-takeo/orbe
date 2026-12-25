import Darwin
import Foundation

struct LeftoverProcessGroup: Hashable, Sendable {
  let number: pid_t
  let record: ProcessGroupRecord
  let marker: String

  private static let reapGrace: TimeInterval = 1
  private static let pollInterval: TimeInterval = 0.02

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

  private struct Tracked {
    let group: LeftoverProcessGroup
    private var ownedAt: UInt64?
    private(set) var isProven = false
    private(set) var isEmpty = false

    init(group: LeftoverProcessGroup) {
      self.group = group
      ownedAt = group.record.time
    }

    mutating func refresh() {
      let now = mach_absolute_time()
      isProven = LeftoverProcessGroup.members(of: group.number).contains(where: isOwned)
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

  private static func startTime(of pid: pid_t) -> UInt64? {
    var usage = rusage_info_v0()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
      }
    }
    return result == 0 ? usage.ri_proc_start_abstime : nil
  }

  private static func environment(of pid: pid_t) -> [String] {
    var name = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
    var buffer = [UInt8](repeating: 0, count: size)
    let header = MemoryLayout<Int32>.size
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > header else { return [] }
    let argumentCount = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    return buffer[header..<size].split(separator: 0, omittingEmptySubsequences: false)
      .dropFirst().drop(while: \.isEmpty).dropFirst(argumentCount)
      .compactMap { String(bytes: $0, encoding: .utf8) }
  }
}
