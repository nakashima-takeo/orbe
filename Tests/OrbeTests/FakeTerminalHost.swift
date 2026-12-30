import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 届いた要求を記録し、決めた返事だけを返す端末ホスト。本物の端末ホストでは決められない順番と時機で返事を返す。
final class FakeTerminalHost: @unchecked Sendable {
  let paths: TerminalHostPaths
  var answersList = true
  private(set) var peers: [FakeHostPeer] = []
  private let listening: any DispatchSourceRead

  init(at stateDirectory: URL = TestScratch.caseDir) throws {
    paths = TerminalHostPaths(stateDirectory: stateDirectory)
    let listener = try UnixSocket.listen(at: paths.socket)
    listening = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
    listening.setEventHandler { [unowned self] in
      if let descriptor = try? UnixSocket.accept(from: listener) { accept(descriptor) }
    }
    listening.setCancelHandler { close(listener) }
    listening.resume()
  }

  var requests: [ScreenMessage] { peers.flatMap(\.requests) }

  var terminals: [FakeHostPeer] {
    peers.filter { peer in
      switch peer.requests.first {
      case .launch, .open: true
      default: false
      }
    }
  }

  var launchSizes: [TerminalSize] {
    requests.compactMap { if case .launch(let launch) = $0 { launch.size } else { nil } }
  }

  func crash() { peers.forEach { $0.close() } }

  // 端末ごとの接続が閉じるより先に、画面側へ端末ホストの終了を伝える。
  func closeListingConnections() {
    peers.filter { $0.requests.first == .listTerminals }.forEach { $0.close() }
  }

  func stop() {
    listening.cancel()
    crash()
  }

  private func accept(_ descriptor: Int32) {
    let peer = FakeHostPeer(descriptor)
    peers.append(peer)
    peer.onRequest = { [unowned self, unowned peer] request in
      switch request {
      case .listTerminals: if answersList { peer.send(.terminalListEnd) }
      // 閉じないと、画面側は相手のプロセス、つまりテストのプロセスを強制終了する。
      case .stopHost: crash()
      default: break
      }
    }
    peer.send(.hello(ghosttyCommit: nil, executable: nil))
  }
}

final class FakeHostPeer: @unchecked Sendable {
  private(set) var requests: [ScreenMessage] = []
  private(set) var isClosed = false
  var onRequest: ((ScreenMessage) -> Void)?
  private let connection: FramedConnection
  private let sendQueue = DispatchQueue(label: "dev.orbe.tests.fake-host-peer.send")

  init(_ descriptor: Int32) {
    connection = FramedConnection(
      descriptor: descriptor, receiveQueue: .main, sendQueue: sendQueue)
    connection.begin(
      onFrame: { [weak self] frame in
        guard let self, let request = ScreenMessage(frame) else { return }
        requests.append(request)
        onRequest?(request)
      }, onClose: { [weak self] in self?.isClosed = true })
  }

  deinit { connection.close() }

  var input: String {
    let bytes = requests.flatMap { request in
      switch request {
      case .input(let bytes), .paste(let bytes): return bytes
      default: return []
      }
    }
    return String(bytes: bytes, encoding: .utf8) ?? ""
  }

  func send(_ messages: HostMessage...) { connection.send(messages.flatMap(\.frames)) }
  func flush() { sendQueue.sync {} }
  func suspendReceiving() { XCTAssertTrue(connection.suspendReceiving()) }
  func resumeReceiving() { connection.resumeReceiving() }
  func close() { connection.close() }
}

extension TerminalState {
  static let blank = TerminalState(
    title: nil, workingDirectory: "", isReadingPassword: false, isAtPrompt: false)
}

extension OrbeTestCase {
  // 解放されないウィンドウは、端末ホストが止まると、次のテストの間も端末を開き直す。端末ホストを作った後に呼び、先に離れさせる。
  func leaveAtTeardown(_ terminals: HostTerminals) {
    addTeardownBlock { try HarnessTestSupport.awaitResult { await terminals.leaveAll() } }
  }

  func socketPair() -> (screen: Int32, host: Int32) {
    var ends: [Int32] = [0, 0]
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
    var isOn: Int32 = 1
    for end in ends {
      setsockopt(end, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout<Int32>.size))
    }
    return (ends[0], ends[1])
  }

  func connectedPair() -> (screen: Int32, host: FakeHostPeer) {
    let (screen, host) = socketPair()
    return (screen, FakeHostPeer(host))
  }
}
