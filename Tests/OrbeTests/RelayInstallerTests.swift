import AppKit
import CryptoKit
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RelayInstallerTests: OrbeTestCase {
  typealias State = RelayInstaller.State

  let clock = ManualClock()
  let cloudflare = CloudflareFake()
  private let notifications = NotificationCenter()
  private(set) var installer: RelayInstaller!
  private(set) var broughtToFront = 0

  override func setUpWithError() throws {
    try super.setUpWithError()
    installer = RelayInstaller(
      clientId: "client", program: try .forTest(), send: cloudflare.send,
      clock: clock.makeTimers().clock, notifications: notifications)
    installer.bringToFront = { [unowned self] in broughtToFront += 1 }
  }

  override func tearDown() {
    installer?.leave()
    installer = nil
    super.tearDown()
  }

  func page() throws -> [String: String] {
    let opened = try XCTUnwrap(TestIsolation.openedExternally.last)
    guard case .url(let url) = opened else { return [:] }
    let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  }

  func returnAddress(_ result: [String: String] = ["code": "secret-code"]) throws -> URL {
    let page = try page()
    return try XCTUnwrap(URL(string: page["redirect_uri"] ?? ""))
      .appending(queryItems: [URLQueryItem(name: "state", value: page["state"])])
      .appending(queryItems: result.map { URLQueryItem(name: $0.key, value: $0.value) })
  }

  func authorize(_ operation: RelayInstaller.Operation, for store: RelayStoreFake) throws {
    installer.start(operation, for: store, language: .ja)
    _ = try ReturnVisit.open(returnAddress())
  }

  func finish(
    _ operation: RelayInstaller.Operation, for store: RelayStoreFake,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> State {
    try authorize(operation, for: store)
    waitForResult(file: file, line: line)
    return installer.state
  }

  func waitForResult(file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { installer.state.isResult }, "結果が出る", file: file, line: line)
  }

  func waitForCalls(
    _ call: CloudflareFake.Call, _ count: Int = 1,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { cloudflare.sent(call).count == count }, "\(call) を \(count) 回送る",
      file: file, line: line)
  }

  func testAnInstallationPlacesTheRelayAndRevokesTheAuthorization() throws {
    let store = RelayStoreFake()
    XCTAssertEqual(
      try finish(.install, for: store),
      .done(.placed(.init(kind: .new, isSubdomainNew: false, route: nil))))
    waitForCalls(.revoke)

    XCTAssertEqual(
      cloudflare.calls, [.token, .accounts, .readSubdomain, .put, .expose, .revoke])
    let relay = try XCTUnwrap(store.relay)
    let name = try XCTUnwrap(cloudflare.workers.first)
    XCTAssertEqual(relay.url.absoluteString, "https://\(name).example.workers.dev")
    XCTAssertEqual(relay.account, cloudflare.accounts[0])
    XCTAssertEqual(relay.token.count, 32)
    XCTAssertFalse(installer.hasNewProgram(for: relay))
    let upload = try Upload(XCTUnwrap(cloudflare.sent(.put).first).body)
    XCTAssertEqual(upload.macTokenHash, Data(SHA256.hash(data: relay.token)).base64URL)
    XCTAssertEqual(
      upload.settings["migrations"] as? NSDictionary,
      ["new_tag": "v1", "new_sqlite_classes": ["Room"]])
    XCTAssertEqual(
      cloudflare.sent(.expose).first?.json, ["enabled": true, "previews_enabled": false])
    XCTAssertEqual(
      Set(cloudflare.requests.dropFirst().dropLast().map(\.authorization)),
      ["Bearer \(CloudflareFake.token)"])
    XCTAssertEqual(cloudflare.sent(.revoke).first?.form["token"], CloudflareFake.token)
    XCTAssertFalse(installer.needsManualRevocation)
    XCTAssertEqual(broughtToFront, 1)
  }

  func testTheAuthorizationUsesPKCEAndTheSameReturnAddress() throws {
    _ = try finish(.install, for: RelayStoreFake())
    let (page, exchange) = (try page(), try XCTUnwrap(cloudflare.sent(.token).first).form)
    let verifier = try XCTUnwrap(exchange["code_verifier"])
    XCTAssertEqual(
      page["code_challenge"], Data(SHA256.hash(data: Data(verifier.utf8))).base64URL)
    XCTAssertEqual(page["code_challenge_method"], "S256")
    XCTAssertEqual(page["scope"], "workers-scripts.admin")
    XCTAssertEqual(page["client_id"], "client")
    XCTAssertEqual(exchange["client_id"], "client")
    XCTAssertEqual(exchange["code"], "secret-code")
    XCTAssertEqual(exchange["redirect_uri"], page["redirect_uri"])
  }

  func testAnAccountWithoutASubdomainGetsOne() throws {
    cloudflare.subdomain = nil
    let store = RelayStoreFake()
    XCTAssertEqual(
      try finish(.install, for: store),
      .done(.placed(.init(kind: .new, isSubdomainNew: true, route: nil))))
    let subdomain = try XCTUnwrap(cloudflare.subdomain)
    XCTAssertNotNil(subdomain.wholeMatch(of: #/orbe-[0-9a-f]{16}/#))
    XCTAssertEqual(store.relay?.url.host()?.hasSuffix(".\(subdomain).workers.dev"), true)
  }

  func testTheSamePageIsOpenedAgainWhileWaiting() throws {
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    installer.reopenPage()
    XCTAssertEqual(TestIsolation.openedExternally.count, 2)
    XCTAssertEqual(Set(TestIsolation.openedExternally.map { "\($0)" }).count, 1, "同じ許可の画面を開く")
  }

  func testWaitingEndsAfterTenMinutes() throws {
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    let address = try returnAddress()
    clock.advance(by: 599)
    XCTAssertEqual(installer.state, .running(.install, .authorizing(isOverdue: false)))
    clock.advance(by: 1)
    XCTAssertEqual(installer.state, .failed(.install, .authorizationTimedOut))
    XCTAssertThrowsError(try ReturnVisit.open(address), "受け口を閉じる")
    XCTAssertEqual(cloudflare.calls, [])
  }

  func testTheWaitIsOverdueOnlyAMinuteAfterTheUserReturns() throws {
    let states = [false, true].map { State.running(.install, .authorizing(isOverdue: $0)) }
    func post(_ name: Notification.Name) {
      notifications.post(name: name, object: nil)
      nextTurn()
    }
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    clock.advance(by: 120)
    XCTAssertEqual(installer.state, states[0], "ブラウザーにいる間に、遅れとみなした")
    post(NSApplication.didBecomeActiveNotification)
    clock.advance(by: 30)
    post(NSApplication.didResignActiveNotification)
    clock.advance(by: 60)
    post(NSApplication.didBecomeActiveNotification)
    clock.advance(by: 59)
    XCTAssertEqual(installer.state, states[0], "ブラウザーへ戻っていた時間も数えた")
    clock.advance(by: 1)
    XCTAssertEqual(installer.state, states[1])
    _ = try ReturnVisit.open(returnAddress())
    waitForResult()
    XCTAssertTrue(installer.state.isDone, "遅れて届いた許可を使わない: \(installer.state)")
    clock.advance(by: 60)
    XCTAssertTrue(installer.state.isDone)
  }

  func testLeavingWhileWaitingClosesTheReceiver() throws {
    let store = RelayStoreFake()
    installer.start(.install, for: store, language: .ja)
    let address = try returnAddress()
    installer.leave()
    XCTAssertEqual(installer.state, .idle)
    XCTAssertThrowsError(try ReturnVisit.open(address), "受け口を閉じる")
    XCTAssertEqual(cloudflare.calls, [])
    XCTAssertEqual(
      try finish(.install, for: store),
      .done(.placed(.init(kind: .new, isSubdomainNew: false, route: nil))))
  }

  func testQuittingWhileWaitingClosesTheReceiver() throws {
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    let address = try returnAddress()
    XCTAssertNil(installer.beginShutdown(), "待つ作業が無い")
    XCTAssertThrowsError(try ReturnVisit.open(address), "受け口を閉じる")
    XCTAssertEqual(cloudflare.calls, [])
  }

  func testLeavingWhileWorkingLetsTheWorkFinish() throws {
    let store = RelayStoreFake()
    try authorize(.install, for: store)
    pumpMain(until: { installer.state == .running(.install, .working) })
    installer.leave()
    XCTAssertEqual(installer.state, .running(.install, .working))
    waitForResult()
    XCTAssertNotNil(store.relay)
    waitForCalls(.revoke)
    installer.leave()
    XCTAssertEqual(installer.state, .idle)
  }

  func testOnlyOneOperationRunsAtATime() throws {
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    XCTAssertEqual(TestIsolation.openedExternally.count, 1)
  }

  func testABuildWithoutAClientOrAProgramCannotInstall() throws {
    let key = RelayInstaller.clientIdKey
    BundledResources.root = TestScratch.caseDir
    XCTAssertNil(RelayInstaller.forThisApp(info: [key: "client"]), "置くプログラムが無い")
    try FileManager.default.copyItem(
      at: RelayProgram.sourceDirectory, to: TestScratch.caseDir.appendingPathComponent("relay"))
    XCTAssertNil(RelayInstaller.forThisApp(info: [:]), "クライアントの ID が無い")
    XCTAssertNotNil(RelayInstaller.forThisApp(info: [key: "client"]))
  }
}

extension RelayInstaller.State {
  var isDone: Bool {
    if case .done = self { true } else { false }
  }

  var isResult: Bool {
    switch self {
    case .done, .failed: true
    case .idle, .running: false
    }
  }
}
