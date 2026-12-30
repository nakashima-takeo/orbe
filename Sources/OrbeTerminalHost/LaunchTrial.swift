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
  private static let checkInterval: useconds_t = 10_000

  let paths: TerminalHostPaths
  let identity: String
  let ghosttyCommit: String?
  private let directory: TemporaryDirectory
  private let process: ChildProcess
  private let connection: FramedConnection

  init(
    _ executable: HostExecutable, until deadline: DispatchTime, while isRequested: () -> Bool
  ) throws {
    guard let identity = executable.identity else {
      throw HostSwap.Failure("cannot read the signature of the executable")
    }
    self.identity = identity
    directory = try TemporaryDirectory()
    paths = TerminalHostPaths(stateDirectory: directory.url)
    process = try executable.start(TerminalHostLaunch(paths: paths, mode: .start))
    let greetingDeadline = deadline - Self.steadyPeriod
    var opened: FramedConnection?
    do {
      connection = try Self.connect(
        to: paths, of: process, until: greetingDeadline, while: isRequested)
      opened = connection
      let greeting = try Self.waitForGreeting(
        on: connection, until: greetingDeadline, while: isRequested)
      // 名乗りの値は、起動した後のファイルから読まれる。違えば、起動の前後で置き換わっている。
      guard greeting.executable == identity else {
        throw HostSwap.Failure("the executable changed during the trial")
      }
      ghosttyCommit = greeting.ghosttyCommit
      let steadyEnd = DispatchTime.now() + Self.steadyPeriod
      let exit = try Self.wait(until: steadyEnd, while: isRequested) { [process] in
        process.exitStatus
      }
      guard exit == nil else { throw HostSwap.Failure("the new version exited after greeting") }
    } catch {
      opened?.close()
      process.kill()
      throw error
    }
  }

  func finish() throws(HostSwap.Failure) {
    guard process.exitStatus == nil else { throw HostSwap.Failure("the new version exited") }
    process.kill()
    directory.remove()
  }

  deinit {
    connection.close()
    process.kill()
  }

  private static func connect(
    to paths: TerminalHostPaths, of process: ChildProcess, until deadline: DispatchTime,
    while isRequested: () -> Bool
  ) throws(HostSwap.Failure) -> FramedConnection {
    let descriptor = try wait(until: deadline, while: isRequested) {
      () throws(HostSwap.Failure) -> Int32? in
      guard process.exitStatus == nil else {
        throw HostSwap.Failure("the new version exited before listening")
      }
      return try? UnixSocket.connect(to: paths.socket)
    }
    guard let descriptor else { throw HostSwap.Failure("the new version did not listen") }
    let queue = DispatchQueue(label: "dev.orbe.terminal-host.trial", qos: .userInitiated)
    return FramedConnection(descriptor: descriptor, receiveQueue: queue, sendQueue: queue)
  }

  private static func waitForGreeting(
    on connection: FramedConnection, until deadline: DispatchTime, while isRequested: () -> Bool
  ) throws(HostSwap.Failure) -> Greeting {
    let answer = Mutex<Result<Greeting, HostSwap.Failure>?>(nil)
    let failure = HostSwap.Failure("the new version did not greet")
    connection.begin(
      onFrame: { frame in
        guard case .hello(let ghosttyCommit, let executable) = HostMessage(frame) else { return }
        let greeting = Greeting(ghosttyCommit: ghosttyCommit, executable: executable)
        answer.withLock { $0 = .success(greeting) }
      },
      onClose: { answer.withLock { $0 = $0 ?? .failure(failure) } })
    let greeting = try wait(until: deadline, while: isRequested) {
      () throws(HostSwap.Failure) -> Greeting? in
      try answer.withLock { $0 }?.get()
    }
    guard let greeting else { throw failure }
    return greeting
  }

  private static func wait<Value>(
    until deadline: DispatchTime, while isRequested: () -> Bool,
    for value: () throws(HostSwap.Failure) -> Value?
  ) throws(HostSwap.Failure) -> Value? {
    while .now() < deadline {
      guard isRequested() else { throw HostSwap.Failure("the swap is no longer requested") }
      if let value = try value() { return value }
      usleep(checkInterval)
    }
    return nil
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
