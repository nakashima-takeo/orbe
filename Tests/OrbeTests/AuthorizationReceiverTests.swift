import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class AuthorizationReceiverTests: OrbeTestCase {
  private let clock = ManualClock()
  private var receiver: AuthorizationReceiver!
  private var results: [[URLQueryItem]] = []
  private var visitors: [Int32] = []

  override func setUpWithError() throws {
    try super.setUpWithError()
    receiver = try AuthorizationReceiver(
      state: "expected", language: .ja, clock: clock.makeTimers().clock
    ) { [unowned self] in results.append($0) }
  }

  override func tearDown() {
    receiver?.close()
    receiver = nil
    visitors.forEach { close($0) }
    super.tearDown()
  }

  private func address(_ query: String) throws -> URL {
    try XCTUnwrap(URL(string: "\(receiver.redirectURI)?\(query)"))
  }

  private func port() throws -> UInt16 {
    try XCTUnwrap(URL(string: receiver.redirectURI)?.port.flatMap(UInt16.init(exactly:)))
  }

  private func visit() throws -> Int32 {
    let descriptor = try TCP.connect(to: "127.0.0.1", port: port())
    visitors.append(descriptor)
    return descriptor
  }

  private func waitForVisitors(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { clock.scheduled.count == count }, "\(count) 本を受け付ける", file: file, line: line)
  }

  func testTheResultIsReceivedOnceAndThePortIsClosed() throws {
    let reply = try ReturnVisit.open(address("code=a%2Bb&state=expected"))
    pumpMain(until: { !results.isEmpty })
    XCTAssertEqual(
      results,
      [[URLQueryItem(name: "code", value: "a+b"), URLQueryItem(name: "state", value: "expected")]])
    XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
    for header in [
      "Cache-Control: no-store", "Referrer-Policy: no-referrer",
      "Content-Security-Policy: default-src 'none'", "Connection: close",
    ] {
      XCTAssertTrue(reply.contains("\r\n\(header)\r\n"), header)
    }
    XCTAssertTrue(reply.contains(L10n.string(.relayAuthorizationReceived, .ja)))
    XCTAssertFalse(reply.contains("expected"), "要求の値を返さない")
    pumpMain(until: { (try? TCP.isRefused(host: "127.0.0.1", port: port())) == true })
  }

  func testAnythingElseIsIgnored() throws {
    let port = try port()
    let lines = [
      "GET /callback?code=a&state=other HTTP/1.1", "GET /callback?code=a HTTP/1.1",
      "GET /callback?error=access_denied&state=other HTTP/1.1",
      "GET /callback?error=access_denied HTTP/1.1",
      "GET /callback?code=a&state=expected&state=expected HTTP/1.1",
      "GET /callback?code=a&state=other&state=expected HTTP/1.1",
      "GET /callback?code=a&code=b&state=expected HTTP/1.1",
      "GET /start?code=a&state=expected HTTP/1.1", "GET / HTTP/1.1",
      "POST /callback?code=a&state=expected HTTP/1.1", "GET /callback?code=a&state=expected",
      "",
    ]
    for line in lines {
      let descriptor = try TCP.connect(to: "127.0.0.1", port: port)
      defer { close(descriptor) }
      ReturnVisit.send("\(line)\r\n\r\n", on: descriptor)
      XCTAssertTrue(ReturnVisit.reply(on: descriptor).hasPrefix("HTTP/1.1 404 "), line)
    }
    nextTurn()
    XCTAssertEqual(results, [])
    _ = try ReturnVisit.open(address("error=access_denied&state=expected"))
    pumpMain(until: { results.count == 1 }, "待ち続けている")
  }

  func testSilentConnectionsDoNotBlockTheResult() throws {
    for _ in 0..<100 { _ = try visit() }
    _ = try ReturnVisit.open(address("code=a&state=expected"))
    pumpMain(until: { results.count == 1 })
    XCTAssertLessThanOrEqual(clock.scheduled.count, 16)
  }

  func testASlowRequestEndsFiveSecondsAfterItConnected() throws {
    let descriptor = try visit()
    waitForVisitors(1)
    clock.advance(by: 4)
    ReturnVisit.send("GET /", on: descriptor)
    // 後からつないだ接続が応答を受け取ったときには、先に届いた分は読み終えている。
    _ = try ReturnVisit.open(address("state=other"))
    waitForVisitors(1)
    clock.advance(by: 1)
    XCTAssertEqual(clock.scheduled.count, 0)
    XCTAssertEqual(ReturnVisit.reply(on: descriptor), "")
  }

  func testALongFirstLineIsCutOff() throws {
    let descriptor = try visit()
    waitForVisitors(1)
    ReturnVisit.send("GET /" + String(repeating: "a", count: 9_000), on: descriptor)
    waitForVisitors(0)
  }

  func testThePortIsOnlyOnLoopbackAndNotInheritedByChildProcesses() throws {
    let port = try port()
    _ = try visit()
    waitForVisitors(1)
    let descriptors = (0..<1024).filter { descriptor in
      var name = sockaddr_in()
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let status = withUnsafeMutablePointer(to: &name) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          getsockname(Int32(descriptor), $0, &length)
        }
      }
      return status == 0 && name.sin_family == sa_family_t(AF_INET)
        && UInt16(bigEndian: name.sin_port) == port
        && name.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian
    }
    XCTAssertEqual(descriptors.count, 2, "待ち受けと、受け付けた接続")
    for descriptor in descriptors {
      XCTAssertEqual(fcntl(Int32(descriptor), F_GETFD) & FD_CLOEXEC, FD_CLOEXEC)
    }
  }

  func testTwoReceiversUseDifferentPorts() throws {
    let other = try AuthorizationReceiver(
      state: "expected", language: .en, clock: clock.makeTimers().clock
    ) { _ in }
    defer { other.close() }
    XCTAssertNotEqual(other.redirectURI, receiver.redirectURI)
  }
}
