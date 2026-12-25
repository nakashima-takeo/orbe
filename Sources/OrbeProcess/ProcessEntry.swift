import Darwin

public struct ProcessEntry {
  public let parent: pid_t
  public let hasControllingTerminal: Bool

  public init?(pid: pid_t) {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    parent = info.kp_eproc.e_ppid
    hasControllingTerminal = info.kp_proc.p_flag & P_CONTROLT != 0
  }
}
