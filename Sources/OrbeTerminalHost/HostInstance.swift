import Foundation
import OrbePaths
import OrbeTerminalWire

public final class HostInstance: Sendable {
  public enum StartFailure: Error, Equatable {
    case held(by: pid_t?)
    case unavailable(String)
  }

  private static let lockLimit = Duration.seconds(10)
  private static let retryInterval: useconds_t = 10_000

  public let listener: Int32
  private let socket: String
  private let lock: StateDirLock

  private init(listener: Int32, socket: String, lock: StateDirLock) {
    self.listener = listener
    self.socket = socket
    self.lock = lock
  }

  public static func start(at paths: TerminalHostPaths) throws(StartFailure) -> HostInstance {
    let lock = try waitForLock(in: paths.stateDirectory)
    unlink(paths.socket)
    do {
      return HostInstance(
        listener: try UnixSocket.listen(at: paths.socket), socket: paths.socket, lock: lock)
    } catch {
      throw .unavailable(
        "listen \(paths.socket): \(String(cString: strerror(error.code.rawValue)))")
    }
  }

  public func close() {
    // ロックはここで外さず、プロセスの終了に任せる。先に外すと、次の端末ホストが開いたソケットを消すことがある。
    unlink(socket)
    Darwin.close(listener)
  }

  private static func waitForLock(in directory: URL) throws(StartFailure) -> StateDirLock {
    let deadline = SuspendingClock.now + lockLimit
    while true {
      switch StateDirLock.acquire(.terminalHost, in: directory) {
      case .acquired(let lock): return lock
      case .held(let holder):
        guard SuspendingClock.now < deadline else { throw .held(by: holder) }
        usleep(retryInterval)
      case .unavailable(let reason): throw .unavailable(reason)
      }
    }
  }
}
