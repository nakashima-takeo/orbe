import Foundation
import OrbePaths
import OrbeTerminalWire
import os

public final class HostInstance: Sendable {
  public enum StartFailure: Error, Equatable {
    case held(by: pid_t?)
    case lock(reason: StateDirLock.Failure, path: String)
    case listen(code: Int32, path: String)

    package var logPublicSummary: String {
      switch self {
      case .held(let pid): "terminal host lock held by pid \(pid.map(String.init) ?? "unknown")"
      case .lock(let reason, _): reason.summary
      case .listen(let code, _): "listen: \(OrbePaths.posixSummary(code))"
      }
    }
  }

  package static let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.orbe", category: "terminal-host")

  private static let lockLimit = Duration.seconds(10)
  private static let retryInterval: useconds_t = 10_000

  let listener: Int32
  let reportListener: Int32?
  let executable: String?
  let paths: TerminalHostPaths
  let lock: StateDirLock

  private init(
    listener: Int32, reportListener: Int32?, executable: String?, paths: TerminalHostPaths,
    lock: StateDirLock
  ) {
    self.listener = listener
    self.reportListener = reportListener
    self.executable = executable
    self.paths = paths
    self.lock = lock
  }

  public convenience init(
    resuming handover: Handover, at paths: TerminalHostPaths, executable: String?
  ) {
    self.init(
      listener: handover.listener,
      reportListener: handover.reportListener ?? Self.openMissingReportListener(at: paths),
      executable: executable, paths: paths, lock: StateDirLock(fd: handover.lock))
  }

  public static func open(
    holding lock: StateDirLock, at paths: TerminalHostPaths, executable: String?
  ) throws(StartFailure) -> HostInstance {
    // host.sock は最後に開く。画面側は、つながった時点で、端末ホストの準備が済んだとみなす。
    let reportListener = try listen(at: paths.reportSocket)
    do {
      return HostInstance(
        listener: try listen(at: paths.socket), reportListener: reportListener,
        executable: executable, paths: paths, lock: lock)
    } catch {
      unlink(paths.reportSocket)
      Darwin.close(reportListener)
      throw error
    }
  }

  func close() {
    // ロックはここで外さず、プロセスの終了に任せる。先に外すと、次の端末ホストが開いたソケットを消すことがある。
    unlink(paths.socket)
    Darwin.close(listener)
  }

  func closeReportListener() {
    guard let reportListener else { return }
    unlink(paths.reportSocket)
    Darwin.close(reportListener)
  }

  private static func listen(at path: String) throws(StartFailure) -> Int32 {
    unlink(path)
    do {
      return try UnixSocket.listen(at: path)
    } catch {
      throw .listen(code: error.code.rawValue, path: path)
    }
  }

  // 入れ替わった後に終わると、すべてのシェルが止まるので、開けなくても続ける。
  private static func openMissingReportListener(at paths: TerminalHostPaths) -> Int32? {
    do {
      return try listen(at: paths.reportSocket)
    } catch {
      log.warning(
        """
        agent reports unavailable: \(error.logPublicSummary, privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return nil
    }
  }

  public static func waitForLock(in directory: URL) throws(StartFailure) -> StateDirLock {
    let deadline = SuspendingClock.now + lockLimit
    while true {
      switch StateDirLock.acquire(.terminalHost, in: directory) {
      case .acquired(let lock): return lock
      case .held(let holder):
        guard SuspendingClock.now < deadline else { throw .held(by: holder) }
        usleep(retryInterval)
      case .unavailable(let reason, let path): throw .lock(reason: reason, path: path)
      }
    }
  }
}
