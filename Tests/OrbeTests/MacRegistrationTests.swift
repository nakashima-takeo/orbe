import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

@MainActor
final class MacRegistrationTests: OrbeTestCase {
  private func makePair() -> (RemoteMac, Phone) {
    let (mac, phone) = (RemoteMac(), Phone())
    addTeardownBlock { @MainActor in
      phone.hangUp()
      mac.stop()
    }
    return (mac, phone)
  }

  private func makeStandIn() throws -> (StandInMac, Phone) {
    let (mac, phone) = (try StandInMac(), Phone())
    addTeardownBlock { @MainActor in
      phone.hangUp()
      mac.stop()
    }
    return (mac, phone)
  }

  // 1 秒おきのつなぎ直しを、終わるまで進める。
  private func retry(_ phone: Phone, until condition: () -> Bool) {
    pumpMain(until: {
      if condition() { return true }
      if phone.waits.first == 1 { phone.clock.advance(by: 1) }
      return false
    })
  }

  func testAMacIsSavedOnlyAfterBothSidesAgreeInEitherOrder() throws {
    let (liar, phone) = try makeStandIn()
    let registering = phone.register(liar.info())
    let code = try registering.awaitCode()
    pumpMain(until: { registering.registration.isApproved }, "応答が届かない")
    try phone.pass(5)
    XCTAssertNil(registering.attempt.result, "Mac の応答だけで登録した")
    XCTAssertFalse(registering.registration.isAccepted)
    registering.registration.accept("000 000")
    XCTAssertFalse(registering.registration.isAccepted)
    XCTAssertEqual(liar.requests, ["register", "confirm"])
    registering.registration.accept(code)
    awaitConnection(try registering.attempt.value())
    XCTAssertEqual(liar.requests, ["register", "confirm", "watch_state"])

    let (mac, other) = makePair()
    let second = other.register(try mac.offer())
    second.registration.accept(try second.awaitCode())
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    XCTAssertTrue(second.registration.isAccepted)
    XCTAssertNil(second.attempt.result, "利用者の選択だけで登録した")
    XCTAssertEqual(mac.connectionCount, 0)
    try mac.approve()
    awaitConnection(try second.attempt.value())
  }

  private func awaitConnection(
    _ link: MacLink, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { link.status == .connected }, "\(link.status)", file: file, line: line)
  }

  func testNoMoreThanThreeNoncesAreShownToAMacForAnInfo() throws {
    let (mac, phone) = try makeStandIn()
    mac.acceptsLinks = false
    mac.answers["confirm"] = .hangUp
    let info = mac.info()
    let registering = phone.register(info)
    let first = try registering.awaitCode()
    registering.registration.accept(first)
    retry(phone) { registering.registration.code.map { $0 != first } ?? false }
    XCTAssertFalse(registering.registration.isAccepted, "番号が替わっても、選んだ結果が残る")
    retry(phone) { registering.attempt.result != nil }
    XCTAssertEqual(try registering.attempt.failure(), .expired)
    XCTAssertEqual(mac.nonces.count, 3)
    XCTAssertEqual(Set(mac.nonces).count, 3)

    let count = mac.connectionCount
    XCTAssertEqual(try phone.register(info).attempt.failure(), .expired)
    XCTAssertEqual(mac.connectionCount, count, "上限に達した登録の情報でつないだ")
    _ = try phone.register(mac.info()).awaitCode()
  }

  func testNoNonceIsShownUnlessTheCountCanBeSaved() throws {
    let (mac, phone) = try makeStandIn()
    phone.canSave = false
    XCTAssertEqual(try phone.register(mac.info()).attempt.failure(), .notSavedOnDevice)
    XCTAssertEqual(mac.nonces, [])
  }

  func testTheNumberStaysWhileConnectingAgain() throws {
    let (mac, phone) = makePair()
    let registering = phone.register(try mac.offer())
    let code = try registering.awaitCode()
    registering.registration.accept(code)
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    for _ in 0..<4 {
      mac.pending?.visitor?.end()
      phone.awaitWaits([1])
      XCTAssertNil(mac.pending?.visitor)
      phone.clock.advance(by: 1)
      pumpMain(until: { mac.pending?.visitor != nil }, "つなぎ直さない")
      XCTAssertEqual(registering.registration.code, code)
      XCTAssertEqual(mac.pending?.candidate?.code.digits, code)
    }
    registering.registration.suspend()
    pumpMain(until: { mac.pending?.visitor == nil }, "背面でも切らない")
    try mac.approve()
    XCTAssertEqual(registering.registration.code, code)
    registering.registration.resume()
    retry(phone) { registering.attempt.result != nil }
    awaitConnection(try registering.attempt.value())
    XCTAssertEqual(mac.access.devices.count, 1)
  }

  func testTheNumberStaysWhileTheMacCannotBeReached() throws {
    let (mac, phone) = makePair()
    let registering = phone.register(try mac.offer())
    let code = try registering.awaitCode()
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    let port = try XCTUnwrap(mac.port)
    mac.goAway()
    phone.awaitWaits([1])
    let silent = try RemoteListener(address: RemoteMac.loopback, port: port, reusesAddress: true)
    keepSilent(silent)
    for _ in 0..<3 {
      phone.clock.advance(by: 1)
      phone.awaitWaits([10, 10])
      phone.clock.advance(by: 10)
      phone.awaitWaits([1])
      XCTAssertEqual(registering.registration.code, code, "時間切れで番号が消えた")
    }
    phone.tailnet.turn(isUp: false)
    phone.clock.advance(by: 1)
    phone.awaitWaits([1])
    XCTAssertEqual(registering.registration.code, code, "Tailscale が切れて番号が消えた")
    phone.tailnet.turn(isUp: true)
    silent.close()
    mac.comeBack()
    phone.clock.advance(by: 1)
    pumpMain(until: { mac.pending?.visitor != nil }, "つなぎ直さない")
    XCTAssertEqual(registering.registration.code, code)
  }

  func testTheNumberGoesAwayWhenTheMacDeclinesWhileTheDeviceIsAway() throws {
    // ほかに登録が無ければ、Mac は待ち受けもやめる。
    for isListening in [false, true] {
      let (mac, phone) = makePair()
      if isListening { _ = try mac.register() }
      let registering = phone.register(try mac.offer())
      _ = try registering.awaitCode()
      pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
      registering.registration.suspend()
      pumpMain(until: { mac.pending?.visitor == nil }, "背面でも切らない")
      mac.access.decline(try XCTUnwrap(mac.pending?.candidate))
      XCTAssertEqual(mac.port != nil, isListening)
      registering.registration.resume()
      retry(phone) { registering.attempt.result != nil }
      XCTAssertEqual(try registering.attempt.failure(), .expired)
    }
  }

  func testAnInfoThatTheMacNoLongerAcceptsHasExpired() throws {
    let (mac, phone) = makePair()
    let ends: [(String, (RegistrationInfo) throws -> Void)] = [
      (
        "登録済み",
        { info in
          _ = try mac.propose(with: info)
          try mac.approve()
        }
      ),
      ("作り直す前", { _ in _ = try mac.offer() }),
      ("取り下げ", { _ in mac.access.closeRegistration() }),
    ]
    for (name, end) in ends {
      let info = try mac.offer()
      try end(info)
      XCTAssertEqual(try phone.register(info).attempt.failure(), .expired, name)
    }
  }

  func testANumberThatDidNotReachTheMacIsMadeAgain() throws {
    let (mac, phone) = try makeStandIn()
    mac.acceptsLinks = false
    mac.answers["confirm"] = .hangUp
    let registering = phone.register(mac.info())
    let first = try registering.awaitCode()
    pumpMain(until: { mac.nonces.count == 1 }, "乱数が届かない")
    mac.acceptsLinks = true
    mac.answers["confirm"] = nil
    retry(phone) { registering.registration.isApproved }
    let second = try registering.awaitCode(after: first)
    registering.registration.accept(first)
    XCTAssertFalse(registering.registration.isAccepted, "消えた番号で選べた")
    registering.registration.accept(second)
    awaitConnection(try registering.attempt.value())
    XCTAssertEqual(mac.nonces.count, 2)
  }

  func testAMismatchSavesNothingAndTheInfoIsNeverUsedAgain() throws {
    for isApproved in [false, true] {
      let (mac, phone) = makePair()
      let info = try mac.offer()
      let registering = phone.register(info)
      let code = try registering.awaitCode()
      pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
      if isApproved {
        try mac.approve()
        pumpMain(until: { registering.registration.isApproved }, "応答が届かない")
      }
      let rejecting = Attempt<Void, Never> { await registering.registration.reject(code) }
      XCTAssertEqual(try registering.attempt.failure(), .rejected)
      try rejecting.value()
      pumpMain(until: { mac.access.devices.isEmpty && mac.connectionCount == 0 }, "登録が残る")
      XCTAssertEqual(try phone.register(info).attempt.failure(), .expired)
    }
  }

  func testLeavingTheRegistrationEndsIt() throws {
    let (mac, phone) = makePair()
    let registering = phone.register(try mac.offer())
    _ = try registering.awaitCode()
    pumpMain(until: { mac.pending?.visitor != nil }, "番号が届かない")
    registering.registration.cancel()
    XCTAssertEqual(try registering.attempt.failure(), .cancelled)
    pumpMain(until: { mac.pending?.visitor == nil }, "接続が残る")
    phone.awaitWaits([])
  }

  func testNothingIsSentWhileTheKeyIsLocked() throws {
    let (mac, phone) = try makeStandIn()
    phone.lock.lock()
    let registering = phone.register(mac.info())
    pumpMain(until: { phone.lock.watchCount == 1 }, "待っていない")
    XCTAssertEqual(mac.connectionCount, 0)
    phone.lock.unlock()
    _ = try registering.awaitCode()
  }
}
