import Darwin
import Foundation

/// 自ユーザーが待ち受けているローカル TCP ソケットを走査して worktree ルートと照合する境界。
protocol BrowserLiveProcessScanning: Sendable {
  func scan(
    watchedRoots: Set<String>,
    preferredPIDsByKey: [BrowserLiveObservedKey: pid_t]
  ) -> [BrowserLiveListeningSocket]
}

extension BrowserLiveProcessScanning {
  func scan(watchedRoots: Set<String>) -> [BrowserLiveListeningSocket] {
    scan(watchedRoots: watchedRoots, preferredPIDsByKey: [:])
  }
}

/// `libproc` で自ユーザー PID の TCP LISTEN ソケットを抽出し、該当 PID のみ開始時刻・cwd を取得する実装。
struct SystemBrowserLiveProcessScanner: BrowserLiveProcessScanning {
  private static let maxPIDBufferCount = 65_536
  private static let maxFDBufferCount = 65_536

  let excludeSelfPID: Bool
  let rootResolver: @Sendable (String) -> String

  init(
    excludeSelfPID: Bool = true,
    rootResolver: @escaping @Sendable (String) -> String = { GitWorktreeRoot.root(of: $0) }
  ) {
    self.excludeSelfPID = excludeSelfPID
    self.rootResolver = rootResolver
  }

  func scan(
    watchedRoots: Set<String>,
    preferredPIDsByKey: [BrowserLiveObservedKey: pid_t] = [:]
  ) -> [BrowserLiveListeningSocket] {
    guard !watchedRoots.isEmpty else { return [] }
    let selfPID = getpid()
    let pids = listUserPIDs(excluding: excludeSelfPID ? selfPID : nil)
    var cwdCache: [String: String] = [:]
    var candidates: [BrowserLiveListeningSocket] = []

    for pid in pids {
      let addressesByPort = listeningAddressesByPort(for: pid)
      guard !addressesByPort.isEmpty,
        let identity = processIdentity(for: pid),
        let cwd = processWorkingDirectory(for: pid),
        !cwd.isEmpty
      else { continue }

      let worktreeRoot: String
      if let cached = cwdCache[cwd] {
        worktreeRoot = cached
      } else {
        let resolved = rootResolver(cwd)
        cwdCache[cwd] = resolved
        worktreeRoot = resolved
      }
      guard watchedRoots.contains(worktreeRoot) else { continue }

      for (port, rawAddresses) in addressesByPort {
        let addresses = BrowserLivePortFilter.deduplicatedAddresses(rawAddresses)
        guard let displayHost = BrowserLivePortFilter.displayHost(for: addresses) else { continue }
        candidates.append(
          BrowserLiveListeningSocket(
            worktreeRoot: worktreeRoot,
            displayHost: displayHost,
            port: port,
            identity: identity,
            probeAddresses: addresses))
      }
    }

    return Self.collapseWorkers(candidates, preferredPIDsByKey: preferredPIDsByKey)
  }

  /// 同一 `(worktreeRoot, displayHost, port)` に複数ワーカー PID が一致した場合、代表 1 件へ畳み込む。
  static func collapseWorkers(
    _ candidates: [BrowserLiveListeningSocket],
    preferredPIDsByKey: [BrowserLiveObservedKey: pid_t]
  ) -> [BrowserLiveListeningSocket] {
    var grouped: [BrowserLiveObservedKey: [BrowserLiveListeningSocket]] = [:]
    for candidate in candidates {
      grouped[candidate.observedKey, default: []].append(candidate)
    }
    var result: [BrowserLiveListeningSocket] = []
    result.reserveCapacity(grouped.count)
    for (key, group) in grouped {
      let preferredPID = preferredPIDsByKey[key]
      let sorted = group.sorted { $0.identity.pid < $1.identity.pid }
      guard
        let representative = sorted.first(where: { $0.identity.pid == preferredPID })
          ?? sorted.first
      else { continue }
      var mergedAddresses = representative.probeAddresses
      for item in sorted where item.identity != representative.identity {
        mergedAddresses.append(contentsOf: item.probeAddresses)
      }
      result.append(
        BrowserLiveListeningSocket(
          worktreeRoot: key.worktreeRoot,
          displayHost: key.displayHost,
          port: key.port,
          identity: representative.identity,
          probeAddresses: BrowserLivePortFilter.deduplicatedAddresses(mergedAddresses)))
    }
    return result.sorted { $0.observedKey < $1.observedKey }
  }

  private func listUserPIDs(excluding excludedPID: pid_t?) -> [pid_t] {
    let uid = getuid()
    let estimatedBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
    guard estimatedBytes > 0 else { return [] }
    let stride = MemoryLayout<pid_t>.stride
    var capacity = min(Int(estimatedBytes) / stride + 32, Self.maxPIDBufferCount)

    for attempt in 0..<2 {
      var buffer = [pid_t](repeating: 0, count: capacity)
      let bytes = buffer.withUnsafeMutableBytes { raw in
        proc_listpids(UInt32(PROC_UID_ONLY), uid, raw.baseAddress, Int32(raw.count))
      }
      guard bytes > 0 else { return [] }
      let count = Int(bytes) / stride
      if count >= capacity && attempt == 0 && capacity < Self.maxPIDBufferCount {
        capacity = min(capacity * 2, Self.maxPIDBufferCount)
        continue
      }
      return buffer.prefix(count).filter { pid in
        pid > 0 && pid != excludedPID
      }
    }
    return []
  }

  private func listeningAddressesByPort(for pid: pid_t) -> [UInt16: [BrowserLiveProbeAddress]] {
    let fds = listFileDescriptors(for: pid)
    guard !fds.isEmpty else { return [:] }
    let infoSize = Int32(MemoryLayout<socket_fdinfo>.stride)
    var result: [UInt16: [BrowserLiveProbeAddress]] = [:]

    for fdInfo in fds where fdInfo.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
      var socketInfo = socket_fdinfo()
      let ret = proc_pidfdinfo(
        pid, fdInfo.proc_fd, PROC_PIDFDSOCKETINFO, &socketInfo, infoSize)
      guard ret == infoSize,
        socketInfo.psi.soi_kind == SOCKINFO_TCP
      else { continue }
      let tcp = socketInfo.psi.soi_proto.pri_tcp
      guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
      let ini = tcp.tcpsi_ini
      let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
      guard !BrowserLivePortFilter.isExcludedPort(port) else { continue }
      let addresses = BrowserLivePortFilter.classifySocket(
        family: socketInfo.psi.soi_family,
        vflag: ini.insi_vflag,
        ipv4: ini.insi_laddr.ina_46.i46a_addr4,
        ipv6: ini.insi_laddr.ina_6)
      guard !addresses.isEmpty else { continue }
      result[port, default: []].append(contentsOf: addresses)
    }
    return result
  }

  private func listFileDescriptors(for pid: pid_t) -> [proc_fdinfo] {
    let estimatedBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard estimatedBytes > 0 else { return [] }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var capacity = min(Int(estimatedBytes) / stride + 16, Self.maxFDBufferCount)

    for attempt in 0..<2 {
      var buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
      let bytes = buffer.withUnsafeMutableBytes { raw in
        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
      }
      guard bytes > 0 else { return [] }
      let count = Int(bytes) / stride
      if count >= capacity && attempt == 0 && capacity < Self.maxFDBufferCount {
        capacity = min(capacity * 2, Self.maxFDBufferCount)
        continue
      }
      return Array(buffer.prefix(count))
    }
    return []
  }

  private func processIdentity(for pid: pid_t) -> BrowserLiveProcessIdentity? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return BrowserLiveProcessIdentity(
      pid: pid,
      startSec: info.pbi_start_tvsec,
      startUsec: info.pbi_start_tvusec)
  }

  private func processWorkingDirectory(for pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
      let bytes = raw.prefix { $0 != 0 }
      guard !bytes.isEmpty else { return nil }
      return String(bytes: bytes, encoding: .utf8)
    }
  }
}
