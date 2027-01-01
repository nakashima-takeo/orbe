import XCTest

@testable import OrbeRemoteWire

final class SecureChannelTimingTests: OrbeTestCase {
  func testAnIdleConnectionAsksForAReceiptEveryFiveSeconds() throws {
    let pair = try SecurePair()
    for _ in 0..<10 {
      XCTAssertEqual(pair.device.deadline, pair.clock.now + .seconds(5))
      pair.clock.advance(4.9)
      try pair.device.advance()
      XCTAssertTrue(pair.device.takeOutput().isEmpty)
      pair.clock.advance(0.5)
      try pair.device.advance()
      try pair.mac.advance()
      try pair.exchange()
    }
  }

  func testContentSentWhileWaitingIsConfirmedByTheNextRequest() throws {
    let pair = try SecurePair()
    try pair.device.send(Data("a".utf8))
    let first = pair.device.takeRecords()
    XCTAssertEqual(first.count, 2)
    try pair.device.send(Data("b".utf8))
    let second = pair.device.takeRecords()
    XCTAssertEqual(second.count, 1, "応答を待つ間は、確認を求めない")
    pair.clock.advance(6)
    try pair.device.advance()
    XCTAssertTrue(pair.device.takeOutput().isEmpty)

    XCTAssertEqual(try pair.mac.contents(of: first.reduce(Data(), +)), Data("a".utf8))
    XCTAssertEqual(try pair.device.contents(of: pair.mac.takeRecords()[0]), Data())
    XCTAssertFalse(pair.device.isDelivered, "b は、まだ確認されていない")
    let third = pair.device.takeRecords()
    XCTAssertEqual(third.count, 1)
    XCTAssertEqual(
      try pair.mac.contents(of: (second + third).reduce(Data(), +)), Data("b".utf8))
    try pair.exchange()
    XCTAssertTrue(pair.device.isDelivered)
  }

  func testAMissingReceiptEndsTheConnectionAfterTenSeconds() throws {
    let pair = try SecurePair()
    try pair.device.send(Data("a".utf8))
    XCTAssertEqual(pair.device.deadline, pair.clock.now + .seconds(10))
    pair.clock.advance(9.9)
    try pair.device.advance()
    pair.clock.advance(0.5)
    assertFails(.timedOut) { try pair.device.advance() }
  }

  func testALateReceiptEndsTheConnectionEvenWhenTheTimerDidNotRun() throws {
    let pair = try SecurePair()
    try pair.device.send(Data("a".utf8))
    XCTAssertEqual(try pair.mac.contents(of: pair.device.takeOutput()), Data("a".utf8))
    let receipt = pair.mac.takeOutput()
    pair.clock.advance(10)
    assertFails(.timedOut) { try pair.device.contents(of: receipt) }
  }

  func testContentHeldOverASleepIsReadOnlyWithinTwentySeconds() throws {
    for (slept, isRead) in [(20.0, true), (20.1, false), (3600, false)] {
      let pair = try SecurePair()
      try pair.device.send(Data("allow".utf8))
      let held = pair.device.takeOutput()
      pair.clock.advance(slept)
      if isRead {
        XCTAssertEqual(try pair.mac.contents(of: held), Data("allow".utf8))
      } else {
        assertFails(.timedOut, "\(slept)") { try pair.mac.contents(of: held) }
      }
    }
  }

  func testWaitingContentIsNeverSealedAfterItsDeadline() throws {
    let pair = try SecurePair()
    let start = pair.clock.now
    let limit = start + .seconds(15)
    try pair.device.send(Data(count: 300_000), sealedBy: limit)
    try pair.device.send(Data("allow".utf8), sealedBy: limit)
    XCTAssertEqual(pair.device.deadline, start + .seconds(10))
    var received = 0
    assertFails(.timedOut) {
      while true {
        let sent = pair.device.takeOutput()
        pair.clock.advance(9.9)
        received += try pair.mac.contents(of: sent).count
        _ = try pair.device.contents(of: pair.mac.takeOutput())
      }
    }
    XCTAssertEqual(received, 128 << 10, "期限までに暗号化した分だけが届く")
    XCTAssertTrue(pair.device.takeOutput().isEmpty)
  }

  func testTheDeadlineOfWaitingContentIsWatchedUntilItIsSealed() throws {
    let pair = try SecurePair()
    let start = pair.clock.now
    try pair.device.send(Data(count: 64 << 10), sealedBy: start + .seconds(1))
    XCTAssertEqual(pair.device.deadline, start + .seconds(10), "暗号化し終えた分の期限は見ない")
    try pair.device.send(Data("a".utf8), sealedBy: start + .seconds(3))
    try pair.device.send(Data("b".utf8), sealedBy: start + .seconds(2))
    XCTAssertEqual(pair.device.deadline, start + .seconds(2))
    pair.clock.advance(1.5)
    try pair.device.advance()
    pair.clock.advance(0.5)
    assertFails(.timedOut) { try pair.device.advance() }

    let sent = try SecurePair()
    try sent.device.send(Data("a".utf8), sealedBy: sent.clock.now + .seconds(1))
    sent.clock.advance(5)
    XCTAssertEqual(try sent.exchange(), Data("a".utf8))
    XCTAssertTrue(sent.device.isDelivered, "送り終えた本文は、期限を過ぎても確認を待つ")
  }

  func testContentTellsUntilWhenItMayBeUsed() throws {
    let pair = try SecurePair()
    let asked = pair.clock.now
    pair.clock.advance(3)
    try pair.device.send(Data("a".utf8))
    pair.clock.advance(4)
    pair.mac.append(pair.device.takeOutput())
    XCTAssertEqual(try pair.mac.next()?.validUntil, asked + .seconds(20))
  }

  func testNoContentIsReadLaterThanTwentySecondsAfterItWasSealed() throws {
    var oldest = 0.0
    var endedCount = 0
    for seed in 1...300 as ClosedRange<UInt64> {
      var random = SplitMix(seed: seed)
      let pair = try SecurePair()
      let start = pair.clock.now
      let elapsed = { (pair.clock.now - start) / .seconds(1) }
      var heldForMac: [Data] = []
      var heldForDevice: [Data] = []
      do {
        for _ in 0..<200 {
          let sleeps = random.next(below: 20) == 0
          pair.clock.advance(Double(random.next(below: 1000)) / (sleeps ? 40 : 800))
          if !sleeps {
            try pair.device.advance()
            try pair.mac.advance()
          }
          if random.next(below: 3) == 0 {
            try pair.device.send(Data("\(elapsed())\n".utf8))
          }
          heldForMac += pair.device.takeRecords()
          heldForDevice += pair.mac.takeRecords()
          for _ in 0..<random.next(below: 4) where !heldForMac.isEmpty {
            let content = try pair.mac.contents(of: heldForMac.removeFirst())
            let lines = try XCTUnwrap(String(bytes: content, encoding: .utf8))
            for line in lines.split(separator: "\n") {
              oldest = max(oldest, elapsed() - (try XCTUnwrap(Double(line))))
            }
          }
          for _ in 0..<random.next(below: 4) where !heldForDevice.isEmpty {
            let content = try pair.device.contents(of: heldForDevice.removeFirst())
            XCTAssertEqual(content, Data())
          }
        }
      } catch SecureChannelFailure.timedOut {
        endedCount += 1
      }
    }
    XCTAssertLessThanOrEqual(oldest, 20)
    XCTAssertGreaterThan(oldest, 10, "遅れて届いた内容を読む場合を含んでいない")
    XCTAssertGreaterThan(endedCount, 0)
  }
}
