import Foundation
import OrbePaths
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class TerminalHostLinkSwapTests: OrbeTestCase {
  private enum Answer {
    case refusal
    case newVersion
    case disconnection
    case silence
  }

  private final class StandInHost {
    private(set) var requests: [String] = []
    private let running: String?
    private let answer: Answer
    private let listening: DispatchSourceRead
    private var connections: [FramedConnection] = []

    init(at socket: String, running: String?, answer: Answer) throws {
      self.running = running
      self.answer = answer
      let listener = try UnixSocket.listen(at: socket)
      listening = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
      listening.setEventHandler { [unowned self] in
        if let descriptor = try? UnixSocket.accept(from: listener) { greet(descriptor) }
      }
      listening.setCancelHandler { close(listener) }
      listening.resume()
    }

    func stop() {
      listening.cancel()
      connections.forEach { $0.close() }
    }

    private func greet(_ descriptor: Int32) {
      let connection = FramedConnection(
        descriptor: descriptor, receiveQueue: .main, sendQueue: .main)
      connections.append(connection)
      connection.begin(
        onFrame: { [unowned self, unowned connection] frame in
          switch ScreenMessage(frame) {
          case .swapHost(let executable):
            requests.append(executable)
            reply(on: connection)
          case .listTerminals: connection.send(HostMessage.terminalListEnd.frames)
          default: break
          }
        }, onClose: {})
      connection.send(HostMessage.hello(ghosttyCommit: nil, executable: running).frames)
    }

    private func reply(on connection: FramedConnection) {
      switch answer {
      case .refusal: connection.send(HostMessage.swapRefused(reason: "理由").frames)
      case .newVersion:
        connection.send(HostMessage.hello(ghosttyCommit: nil, executable: "later").frames)
      case .disconnection: connection.close()
      case .silence: break
      }
    }
  }

  private static let bundled = URL(fileURLWithPath: "/bin/echo")

  func testTheScreenAsksOnceForItsOwnVersionAndConnectsWhateverTheAnswer() throws {
    let current = try XCTUnwrap(ExecutableIdentity.of(Self.bundled))
    let cases: [(running: String?, answer: Answer)] = [
      (current, .silence), ("other", .refusal), (nil, .newVersion), ("other", .disconnection),
    ]
    for (index, (running, answer)) in cases.enumerated() {
      let name = "名乗り \(running ?? "無し")、答え \(answer)"
      let (link, host) = try link(to: "\(index)", running: running, answer: answer)
      var isLost = false
      link.onLost = { _ in isLost = true }

      XCTAssertNoThrow(try connect(link), name)

      XCTAssertEqual(host.requests, running == current ? [] : [Self.bundled.path], name)
      XCTAssertFalse(isLost, name)
      host.stop()
      pumpMain(until: { isLost }, "\(name): つないだ端末ホストが終わったことが届く")
    }
  }

  func testAHostThatNeverAnswersTheSwapIsReportedAsNotResponding() throws {
    let (link, host) = try link(
      to: "host", running: "other", answer: .silence, swapLimit: .milliseconds(200))
    var isUnresponsive = false
    link.onUnresponsiveChange = { isUnresponsive = $0 }

    let connecting = Task { @MainActor in try await link.connect() }
    pumpMain(until: { isUnresponsive }, "応答が無いことが届く")

    XCTAssertEqual(host.requests, [Self.bundled.path])
    host.stop()
    _ = try HarnessTestSupport.awaitResult { await connecting.result }
  }

  private func link(
    to folder: String, running: String?, answer: Answer, swapLimit: Duration = .seconds(60)
  ) throws -> (TerminalHostLink, StandInHost) {
    let folder = TestScratch.caseDir.appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let paths = TerminalHostPaths(stateDirectory: folder)
    let host = try StandInHost(at: paths.socket, running: running, answer: answer)
    addTeardownBlock { @MainActor in host.stop() }
    let launch: TerminalHostLink.Launch = { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    let link = TerminalHostLink(
      paths, executable: Self.bundled, swapLimit: swapLimit, launch: launch)
    return (link, host)
  }

  private func connect(_ link: TerminalHostLink) throws {
    try HarnessTestSupport.awaitResult { try await link.connect() }
  }
}
