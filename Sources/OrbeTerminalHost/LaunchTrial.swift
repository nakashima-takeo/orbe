import Foundation
import OrbePaths
import OrbeTerminalWire
import Synchronization

// 新しい版を、専用の空の state ディレクトリで、通常どおり起動したもの。
final class LaunchTrial {
  private struct Greeting {
    let ghosttyCommit: String?
    let executable: String?
  }

  // 名乗った直後に終わる版へ入れ替わると、すべてのシェルが止まるので、動き続けることも見る。
  private static let steadyPeriod = DispatchTimeInterval.seconds(1)
  private static let retryInterval: useconds_t = 10_000

  let paths: TerminalHostPaths
  private let identity: String?
  private let directory: TemporaryDirectory
  private let process: ChildProcess
  private let connection: FramedConnection
  private let greeting: Greeting

  init(_ executable: HostExecutable, until deadline: DispatchTime) throws {
    directory = try TemporaryDirectory()
    paths = TerminalHostPaths(stateDirectory: directory.url)
    identity = executable.identity
    process = try executable.start(TerminalHostLaunch(paths: paths, mode: .start))
    let greetingDeadline = deadline - Self.steadyPeriod
    do {
      connection = try Self.connect(to: paths, of: process, until: greetingDeadline)
      greeting = try Self.waitForGreeting(on: connection, until: greetingDeadline)
      guard process.waitForExit(until: .now() + Self.steadyPeriod) == nil else {
        throw HostSwap.Failure("the new version exited after greeting")
      }
    } catch {
      process.kill()
      throw error
    }
  }

  var ghosttyCommit: String? { greeting.ghosttyCommit }

  // 試した版の cdhash を返す。
  func finish() throws(HostSwap.Failure) -> String {
    guard process.exitStatus == nil else { throw HostSwap.Failure("the new version exited") }
    process.kill()
    directory.remove()
    // 名乗りの値は、起動した後のファイルから読まれる。違えば、起動の前後で置き換わっている。
    guard let identity, greeting.executable == identity else {
      throw HostSwap.Failure("the executable changed during the trial")
    }
    return identity
  }

  deinit {
    connection.close()
    process.kill()
  }

  private static func connect(
    to paths: TerminalHostPaths, of process: ChildProcess, until deadline: DispatchTime
  ) throws(HostSwap.Failure) -> FramedConnection {
    while process.exitStatus == nil {
      if let descriptor = try? UnixSocket.connect(to: paths.socket) {
        let queue = DispatchQueue(label: "dev.orbe.terminal-host.trial", qos: .userInitiated)
        return FramedConnection(descriptor: descriptor, receiveQueue: queue, sendQueue: queue)
      }
      guard .now() < deadline else { throw HostSwap.Failure("the new version did not listen") }
      usleep(retryInterval)
    }
    throw HostSwap.Failure("the new version exited before listening")
  }

  private static func waitForGreeting(
    on connection: FramedConnection, until deadline: DispatchTime
  ) throws(HostSwap.Failure) -> Greeting {
    let greeting = Mutex<Greeting?>(nil)
    let settled = DispatchSemaphore(value: 0)
    connection.begin(
      onFrame: { frame in
        guard case .hello(let ghosttyCommit, let executable) = HostMessage(frame) else { return }
        greeting.withLock { $0 = Greeting(ghosttyCommit: ghosttyCommit, executable: executable) }
        settled.signal()
      },
      onClose: { settled.signal() })
    _ = settled.wait(timeout: deadline)
    guard let greeting = greeting.withLock({ $0 }) else {
      connection.close()
      throw HostSwap.Failure("the new version did not greet")
    }
    return greeting
  }
}

private final class TemporaryDirectory {
  let url: URL

  init() throws(HostSwap.Failure) {
    let name = FileManager.default.temporaryDirectory.appendingPathComponent("orbe-swap.XXXXXX")
    var path = Array(name.path.utf8CString)
    guard mkdtemp(&path) != nil else {
      throw HostSwap.Failure("mkdtemp: \(String(cString: strerror(errno)))")
    }
    url = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
  }

  deinit {
    remove()
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}
