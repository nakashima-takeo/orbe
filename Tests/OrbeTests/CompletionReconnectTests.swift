import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

final class CompletionReconnectTests: OrbeTestCase {
  private final class StandInOrbe {
    private let received = LockedBox("")
    private let listening: any DispatchSourceRead
    private var connection: FileHandle?

    init(at socket: String) throws {
      unlink(socket)
      let listener = try UnixSocket.listen(at: socket)
      listening = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
      listening.setEventHandler { [unowned self] in
        guard let descriptor = try? UnixSocket.accept(from: listener) else { return }
        let connection = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        connection.readabilityHandler = { [received] in
          let arrived = $0.availableData
          if arrived.isEmpty { $0.readabilityHandler = nil }
          received.mutate { $0 += String(bytes: arrived, encoding: .utf8) ?? "" }
        }
        self.connection = connection
      }
      listening.setCancelHandler { close(listener) }
      listening.resume()
    }

    func waitFor(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
      pumpMain(
        until: { received.get().contains(message) }, timeout: ControlProcess.tabSettleTimeout,
        "届いた要求: \(received.get())", file: file, line: line)
    }

    func send(_ message: String) throws {
      try XCTUnwrap(connection).write(contentsOf: Data("\(message)\n".utf8))
    }

    func stop() {
      listening.cancel()
      connection?.readabilityHandler = nil
      try? connection?.close()
      connection = nil
    }
  }

  func testCompletionContinuesInARunningShellAfterOrbeIsReplaced() throws {
    let home = TestScratch.caseDir
    try Data().write(to: home.appendingPathComponent(".zshrc"))
    let socket = home.appendingPathComponent("orbe 1.sock").path
    let shimDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../app/zsh").standardizedFileURL
    var launch = ShellLaunch.program(["/bin/zsh", "-o", "NO_GLOBAL_RCS", "-i"])
    launch.environment += [
      "HOME=\(home.path)", "HISTFILE=/dev/null", "TERM=xterm-256color",
      "ZDOTDIR=\(shimDirectory.path)", "ORBE_SOCK=\(socket)", "ORBE_TAB=1",
    ].map { Array($0.utf8) }
    let first = try StandInOrbe(at: socket)
    let shell = try host(launch)
    shell.type("a")
    first.waitFor(#""buffer":"a""#)

    first.stop()
    let second = try StandInOrbe(at: socket)
    addTeardownBlock { second.stop() }
    shell.type("b")
    second.waitFor(#""buffer":"ab""#)
    shell.type("\t")
    second.waitFor("completion_accept")
    try second.send(#"{"jsonrpc":"2.0","id":1,"result":{"buffer":"ab-chosen","cursor":9}}"#)

    second.waitFor(#""buffer":"ab-chosen""#)
  }
}
