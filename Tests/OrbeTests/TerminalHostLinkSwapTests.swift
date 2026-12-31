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
    case unsupported
    case silence
  }

  private enum Reply: CaseIterable {
    case greeting
    case swapAnswer
    case terminalList
  }

  private final class StandInHost {
    private static let swapKind: UInt8 = 14
    private(set) var requests: [String] = []
    private let socket: String
    private let running: String?
    private let answer: Answer
    private var withheld: Reply?
    private var sendWithheld: (() -> Void)?
    private let listening: DispatchSourceRead
    private var connections: [FramedConnection] = []

    init(at socket: String, running: String?, answer: Answer, withholding withheld: Reply?) throws {
      self.socket = socket
      self.running = running
      self.answer = answer
      self.withheld = withheld
      let listener = try UnixSocket.listen(at: socket)
      listening = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
      listening.setEventHandler { [unowned self] in
        if let descriptor = try? UnixSocket.accept(from: listener) { greet(descriptor) }
      }
      listening.setCancelHandler { close(listener) }
      listening.resume()
    }

    func sendWithheldReply() {
      withheld = nil
      sendWithheld?()
    }

    func removeSocket() throws { try FileManager.default.removeItem(atPath: socket) }

    func announceEnding() {
      connections.forEach { $0.send(HostMessage.ending.frames) }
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
            send(.swapAnswer) { [unowned self] in answerSwap(on: connection) }
          case .listTerminals:
            send(.terminalList) { connection.send(HostMessage.terminalListEnd.frames) }
          default: break
          }
        }, onClose: {})
      send(.greeting) { [running] in
        connection.send(HostMessage.hello(ghosttyCommit: nil, executable: running).frames)
      }
    }

    private func send(_ reply: Reply, _ send: @escaping () -> Void) {
      if reply == withheld { sendWithheld = send } else { send() }
    }

    private func answerSwap(on connection: FramedConnection) {
      switch answer {
      case .refusal: connection.send(HostMessage.swapRefused(reason: "理由").frames)
      case .newVersion:
        connection.send(HostMessage.hello(ghosttyCommit: nil, executable: "later").frames)
      case .disconnection: connection.close()
      case .unsupported: connection.send(HostMessage.unsupported(kind: Self.swapKind).frames)
      case .silence: break
      }
    }
  }

  private static let bundled = URL(fileURLWithPath: "/bin/echo")

  func testTheScreenAsksOnceForItsOwnVersionAndConnectsWhateverTheAnswer() throws {
    let current = try XCTUnwrap(ExecutableIdentity.of(Self.bundled))
    let cases: [(running: String?, answer: Answer)] = [
      (current, .silence), ("other", .refusal), (nil, .newVersion), ("other", .disconnection),
      (nil, .unsupported),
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

  func testOnlyAHostThatAnnouncedItsEndIsTakenAsHavingQuit() throws {
    let current = ExecutableIdentity.of(Self.bundled)
    let ends: [(announced: Bool, expected: TerminalHostLink.HostEnd)] = [
      (true, .quit), (false, .crashed),
    ]
    for (isAnnounced, expected) in ends {
      let (link, host) = try link(to: "\(isAnnounced)", running: current, answer: .silence)
      var end: TerminalHostLink.HostEnd?
      link.onLost = { end = $0 }
      try connect(link)

      if isAnnounced { host.announceEnding() } else { try host.removeSocket() }
      host.stop()

      pumpMain(until: { end != nil }, "\(expected): 端末ホストが終わったことが届く")
      XCTAssertEqual(end, expected)
    }
  }

  func testAHostThatDoesNotReplyIsReportedAsNotRespondingUntilItReplies() throws {
    let (short, long) = (Duration.milliseconds(200), Duration.seconds(60))
    for reply in Reply.allCases {
      let isSwap = reply == .swapAnswer
      let (link, host) = try link(
        to: "\(reply)", running: "other", answer: .newVersion, withholding: reply,
        answerLimit: isSwap ? long : short, swapLimit: isSwap ? short : long)
      var isUnresponsive = false
      link.onUnresponsiveChange = { isUnresponsive = $0 }
      let connecting = Task { @MainActor in try await link.connect() }
      pumpMain(until: { isUnresponsive }, "\(reply): 応答が無いことが届く")

      host.sendWithheldReply()

      XCTAssertNoThrow(
        try HarnessTestSupport.awaitResult { try await connecting.value }, "\(reply)")
      XCTAssertFalse(isUnresponsive, "\(reply): 応答した後")
    }
  }

  private func link(
    to folder: String, running: String?, answer: Answer, withholding withheld: Reply? = nil,
    answerLimit: Duration = .seconds(60), swapLimit: Duration = .seconds(60)
  ) throws -> (TerminalHostLink, StandInHost) {
    let folder = TestScratch.caseDir.appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let paths = TerminalHostPaths(stateDirectory: folder)
    let host = try StandInHost(
      at: paths.socket, running: running, answer: answer, withholding: withheld)
    addTeardownBlock { @MainActor in host.stop() }
    let launch: TerminalHostLink.Launch = { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    let link = TerminalHostLink(
      paths, executable: Self.bundled, answerLimit: answerLimit, swapLimit: swapLimit,
      launch: launch)
    return (link, host)
  }

  private func connect(_ link: TerminalHostLink) throws {
    try HarnessTestSupport.awaitResult { try await link.connect() }
  }
}
