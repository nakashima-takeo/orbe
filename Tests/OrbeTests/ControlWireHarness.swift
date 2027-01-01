import AppKit
import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlServer {
  func connect(_ fake: FakeControlTarget?) { (target, screen) = (fake, fake) }

  func connect(_ wc: WindowController) { (target, screen) = (wc.session, wc) }

  func start(_ fake: FakeControlTarget) { start(target: fake, screen: fake) }

  func start(_ wc: WindowController) { start(target: wc.session, screen: wc) }
}

final class ControlWire: WireClient {
  let target: FakeControlTarget?
  let jobs: JobRunner
  private let ownedHarness: HarnessRuntime?
  private let ownsServer: Bool

  init(target: FakeControlTarget?, jobs: JobRunner? = nil) {
    self.target = target
    ownsServer = true
    (ownedHarness, self.jobs) = MainActor.assumeIsolated { () -> (HarnessRuntime?, JobRunner) in
      if let jobs { return (nil, jobs) }
      let harness = HarnessRuntime.open(for: .absentOrEmpty)
      return (
        harness,
        JobRunner(
          extensionCatalog: { _ in nil },
          workspaceFolder: {
            $0 == FakeControlTarget.workspaceId ? TestScratch.caseDir.path : nil
          }, windowUsage: { WorktreeUsage() }, harness: JobConversations(harness))
      )
    }
    ControlServer.shared.connect(target)
    ControlServer.shared.jobs = self.jobs
    super.init(fd: Self.openConnection())
  }

  init(sharingServerWith first: ControlWire) {
    (target, jobs) = (first.target, first.jobs)
    (ownedHarness, ownsServer) = (nil, false)
    super.init(fd: Self.openConnection())
  }

  private static func openConnection() -> Int32 {
    var fds: [Int32] = [-1, -1]
    let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
    precondition(made == 0, "socketpair に失敗した（errno=\(errno)）")
    silencePipeSignal(fds[1])
    ControlServer.shared.adopt(fd: fds[1])
    return fds[0]
  }

  override func teardown() {
    super.teardown()
    guard ownsServer else { return }
    ControlServer.shared.connect(nil)
    ControlServer.shared.jobs = nil
    ControlServer.shared.onQuitForUpdate = { $0(false) }
    closeJobs()
  }

  private func closeJobs() {
    guard let ownedHarness else { return }
    MainActor.assumeIsolated {
      var isReady = false
      jobs.whenReady { isReady = true }
      pumpMain(until: { isReady }, "ジョブ基盤が使えるようにならない")
      jobs.close()
      ownedHarness.finalizeForTermination()
    }
  }
}

class WireClient {
  private static let deadlineSeconds: TimeInterval = 10
  private static let stepSeconds: TimeInterval = 0.005

  private var clientFD: Int32
  private var pending = Data()
  private var barrierSeq = 0
  private var readable: CFFileDescriptor?

  init(fd: Int32) {
    clientFD = fd
    Self.silencePipeSignal(fd)
    let flags = fcntl(fd, F_GETFL)
    precondition(flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0, "O_NONBLOCK 失敗")

    let descriptor = CFFileDescriptorCreate(nil, fd, false, { _, _, _ in }, nil)
    if let descriptor, let source = CFFileDescriptorCreateRunLoopSource(nil, descriptor, 0) {
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }
    readable = descriptor
  }

  static func silencePipeSignal(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  }

  func teardown() {
    if let readable { CFFileDescriptorInvalidate(readable) }
    readable = nil
    if clientFD >= 0 {
      Darwin.close(clientFD)
      clientFD = -1
    }
  }

  func send(
    _ request: [String: Any], file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let data = try? JSONSerialization.data(withJSONObject: request) else {
      XCTFail("リクエストを JSON へ直列化できない: \(request)", file: file, line: line)
      return
    }
    sendRaw(data + Data([0x0A]), file: file, line: line)
  }

  func request(
    id: Int, method: String, params: [String: Any] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) -> [String: Any]? {
    send(
      ["jsonrpc": "2.0", "id": id, "method": method, "params": params], file: file, line: line)
    let response = nextResponse(file: file, line: line)
    XCTAssertEqual(
      response?["id"] as? Int, id,
      "\(method) の応答 id がずれた（行と応答の対応が崩れている）", file: file, line: line)
    return response
  }

  func sendRaw(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) {
    transmit(bytes, file: file, line: line)
  }

  func receive(_ bytes: ArraySlice<UInt8>) { pending.append(contentsOf: bytes) }

  final func transmit(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) {
    var sent = 0
    var waited: TimeInterval = 0
    while sent < bytes.count {
      let n = bytes.withUnsafeBytes { raw -> Int in
        let base = raw.bindMemory(to: UInt8.self).baseAddress!
        return Darwin.write(clientFD, base + sent, bytes.count - sent)
      }
      if n > 0 {
        sent += n
        waited = 0
        continue
      }
      if n < 0 && errno == EINTR { continue }
      if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        guard waited < Self.deadlineSeconds else {
          XCTFail("送信バッファが空かない（サーバが読み進めていない）", file: file, line: line)
          return
        }
        var pfd = pollfd(fd: clientFD, events: Int16(POLLOUT), revents: 0)
        if poll(&pfd, 1, Int32(Self.stepSeconds * 1000)) == 0 { waited += Self.stepSeconds }
        continue
      }
      return
    }
  }

  func nextResponse(file: StaticString = #filePath, line: UInt = #line) -> [String: Any]? {
    let raw: Data
    switch nextLine() {
    case .line(let data): raw = data
    case .eof:
      XCTFail("応答の前にサーバが接続を畳んだ", file: file, line: line)
      return nil
    case .timedOut:
      XCTFail("応答が 1 行も返らない（無応答のままハングする契約違反）", file: file, line: line)
      return nil
    }
    guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
      let shown = String(bytes: raw, encoding: .utf8) ?? "<非 UTF-8 \(raw.count) バイト>"
      XCTFail("応答が JSON オブジェクトでない: \(shown)", file: file, line: line)
      return nil
    }
    return obj
  }

  @discardableResult func barrier(file: StaticString = #filePath, line: UInt = #line) -> [String:
    Any]?
  {
    barrierSeq += 1
    let id = "barrier-\(barrierSeq)"
    send(["jsonrpc": "2.0", "id": id, "method": "list_workspaces"], file: file, line: line)
    let response = nextResponse(file: file, line: line)
    XCTAssertEqual(
      response?["id"] as? String, id,
      "barrier より先に別の応答が届いた＝直前の行が応答を出している", file: file, line: line)
    return response
  }

  func waitForDisconnect(file: StaticString = #filePath, line: UInt = #line) {
    if receive(until: { false }) != .closed {
      XCTFail("接続が切れない", file: file, line: line)
    }
  }

  enum Reception {
    case done
    case closed
    case timedOut
  }

  final func receive(until isDone: () -> Bool) -> Reception {
    var buf = [UInt8](repeating: 0, count: 4096)
    var reception = Reception.timedOut
    defer { wakeWhenReadable(false) }
    waitUntil(Self.deadlineSeconds) {
      while !isDone() {
        let n = read(clientFD, &buf, buf.count)
        if n > 0 {
          receive(buf[0..<n])
          continue
        }
        if n < 0 && errno == EINTR { continue }
        if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
          wakeWhenReadable(true)
          return false
        }
        reception = .closed
        return true
      }
      reception = .done
      return true
    }
    return reception
  }

  private enum LineOutcome {
    case line(Data)
    case eof
    case timedOut
  }

  private func nextLine() -> LineOutcome {
    var buf = [UInt8](repeating: 0, count: 4096)
    var outcome: LineOutcome?
    defer { wakeWhenReadable(false) }
    waitUntil(Self.deadlineSeconds) {
      outcome = takeLine(&buf)
      if outcome == nil { wakeWhenReadable(true) }
      return outcome != nil
    }
    return outcome ?? .timedOut
  }

  private func wakeWhenReadable(_ enabled: Bool) {
    guard let readable else { return }
    if enabled {
      CFFileDescriptorEnableCallBacks(readable, kCFFileDescriptorReadCallBack)
    } else {
      CFFileDescriptorDisableCallBacks(readable, kCFFileDescriptorReadCallBack)
    }
  }

  private func takeLine(_ buf: inout [UInt8]) -> LineOutcome? {
    while true {
      if let nl = pending.firstIndex(of: 0x0A) {
        let line = Data(pending[pending.startIndex..<nl])
        pending.removeSubrange(pending.startIndex...nl)
        return .line(line)
      }
      let n = read(clientFD, &buf, buf.count)
      if n > 0 {
        receive(buf[0..<n])
        continue
      }
      if n == 0 { return .eof }
      if errno == EINTR { continue }
      guard errno == EAGAIN || errno == EWOULDBLOCK else { return .eof }
      return nil
    }
  }
}
