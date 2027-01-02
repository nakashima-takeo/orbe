import XCTest

@testable import OrbeRemoteWire

final class SecureChannelTerminalTests: OrbeTestCase {
  private struct Arrived {
    var requests: [ReceivedTerminal<TerminalRequest>] = []
    var updates: [ReceivedTerminal<TerminalUpdate>] = []
    var contents = Data()
  }

  private func hello(_ verbs: String...) -> HelloReply {
    HelloReply(
      macId: UUID(), macName: "", endpoint: "", orbeVersion: "", verbs: verbs,
      now: RemoteTimestamp(Date(timeIntervalSince1970: 0)))
  }

  private func request(_ stream: TerminalStreamID) -> OpenTerminalRequest {
    OpenTerminalRequest(tabId: 1, stream: stream)
  }

  @discardableResult
  private func exchange(_ pair: SecurePair) throws -> Arrived {
    var arrived = Arrived()
    while true {
      let (toMac, toDevice) = (pair.device.takeOutput(), pair.mac.takeOutput())
      guard !toMac.isEmpty || !toDevice.isEmpty else { return arrived }
      pair.mac.append(toMac)
      while let received = try pair.mac.next(including: TerminalRequest.self) {
        switch received {
        case .content(let content): arrived.contents += content.bytes
        case .terminal(let request): arrived.requests.append(request)
        }
      }
      pair.device.append(toDevice)
      while let received = try pair.device.next(including: TerminalUpdate.self) {
        switch received {
        case .content(let content): arrived.contents += content.bytes
        case .terminal(let update): arrived.updates.append(update)
        }
      }
    }
  }

  private func open(_ pair: SecurePair) throws -> TerminalStreamID {
    let stream = try XCTUnwrap(pair.device.openTerminal(allowedBy: hello("open_terminal")))
    try pair.mac.acceptTerminal(request(stream))
    XCTAssertTrue(try pair.mac.send(.passwordInput(false), on: stream))
    XCTAssertEqual(try exchange(pair).updates.map(\.message), [.passwordInput(false)])
    return stream
  }

  private func fill(_ channel: SecureChannel, _ stream: TerminalStreamID) throws {
    while channel.terminalRoom > 0 {
      let output = TerminalUpdate.output(Data(count: min(channel.terminalRoom, 1000)))
      XCTAssertTrue(try channel.send(output, on: stream))
    }
    XCTAssertFalse(try channel.send(.screenEnd, on: stream))
  }

  func testMessagesOfBothSidesArriveOnTheirStreamsWithTheTimeTheyMayBeUsed() throws {
    let pair = try SecurePair()
    let (first, second) = (try open(pair), try open(pair))
    XCTAssertNotEqual(first, second)
    let asked = pair.clock.now
    pair.clock.advance(3)
    let limit = pair.clock.now + .seconds(15)
    XCTAssertTrue(try pair.device.send(.input(Data("a".utf8)), on: second, sealedBy: limit))
    XCTAssertTrue(try pair.device.send(.takeControl, on: first, sealedBy: limit))
    try pair.mac.send(Data("b".utf8))
    XCTAssertTrue(try pair.mac.send(.screenEnd, on: second))

    let arrived = try exchange(pair)
    XCTAssertEqual(arrived.requests.map(\.stream), [second, first])
    XCTAssertEqual(arrived.requests.map(\.message), [.input(Data("a".utf8)), .takeControl])
    XCTAssertEqual(arrived.requests.map(\.validUntil), [asked, asked].map { $0 + .seconds(20) })
    XCTAssertEqual(arrived.updates.map(\.stream), [second])
    XCTAssertEqual(arrived.updates.map(\.message), [.screenEnd])
    XCTAssertEqual(arrived.contents, Data("b".utf8))
  }

  func testNothingAboutTerminalsIsSentBeforeTheOtherSideKnowsThem() throws {
    let pair = try SecurePair()
    XCTAssertNil(pair.device.openTerminal(allowedBy: hello("hello", "watch_state")))
    let unknown = TerminalStreamID(rawValue: 1)
    let limit = pair.clock.now + .seconds(15)
    XCTAssertTrue(try pair.device.send(.close, on: unknown, sealedBy: limit))
    XCTAssertTrue(try pair.mac.send(.screenEnd, on: unknown))
    XCTAssertTrue(pair.device.takeOutput().isEmpty && pair.mac.takeOutput().isEmpty)

    let stream = try XCTUnwrap(pair.device.openTerminal(allowedBy: hello("open_terminal")))
    XCTAssertFalse(try pair.device.send(.close, on: stream, sealedBy: limit))
    XCTAssertTrue(pair.device.takeOutput().isEmpty, "受け入れられる前に送ると、接続が切れる")
    try pair.mac.acceptTerminal(request(stream))
    XCTAssertTrue(try pair.mac.send(.screenEnd, on: stream))
    try exchange(pair)
    XCTAssertTrue(try pair.device.send(.close, on: stream, sealedBy: limit))
    XCTAssertEqual(try exchange(pair).requests.map(\.message), [.close])
  }

  func testATerminalRecordEndsAConnectionThatHasNoTerminals() throws {
    let record: [UInt8] = [3, 0, 0, 0, 1, 1, 0x61]
    let untouched = try RawDevice()
    untouched.mac.append(try untouched.record(record))
    assertFails(.rejected) { try untouched.mac.next(including: TerminalRequest.self) }

    let reader = try RawDevice()
    try reader.mac.acceptTerminal(request(TerminalStreamID(rawValue: 1)))
    assertFails(.rejected, "本文だけを読む側") { try reader.mac.contents(of: reader.record(record)) }

    let accepting = try RawDevice()
    try accepting.mac.acceptTerminal(request(TerminalStreamID(rawValue: 1)))
    accepting.mac.append(try accepting.record(record))
    guard case .terminal(let received)? = try accepting.mac.next(including: TerminalRequest.self)
    else { return XCTFail("受け入れた端末の中身が読めない") }
    XCTAssertEqual(received.message, .input(Data([0x61])))
  }

  func testUnknownKindsAreSkippedAndBrokenContentsEndTheConnection() throws {
    let accept = { () throws -> RawDevice in
      let device = try RawDevice()
      try device.mac.acceptTerminal(self.request(TerminalStreamID(rawValue: 1)))
      return device
    }
    let device = try accept()
    for plaintext: [UInt8] in [[3, 0, 0, 0, 1, 200, 7], [3, 0, 0, 0, 2, 6, 7]] {
      device.mac.append(try device.record(plaintext))
      XCTAssertNil(try device.mac.next(including: TerminalRequest.self), "\(plaintext)")
    }
    XCTAssertEqual(try device.mac.contents(of: device.record([0, 7])), Data([7]))

    for plaintext: [UInt8] in [
      [3], [3, 0, 0, 0, 1], [3, 0, 0, 0, 1, 6, 7], [3, 0, 0, 0, 1, 2, 0xFF],
    ] {
      let device = try accept()
      device.mac.append(try device.record(plaintext))
      assertFails(.rejected, "\(plaintext)") {
        try device.mac.next(including: TerminalRequest.self)
      }
    }
  }

  func testAStreamIsAcceptedByTheFirstRecordEvenOfAnUnknownKind() throws {
    let other = try RawDevice()
    let opener = other.mac
    let stream = try XCTUnwrap(opener.openTerminal(allowedBy: hello("open_terminal")))
    let limit = ContinuousClock.now + .seconds(15)
    XCTAssertFalse(try opener.send(.takeControl, on: stream, sealedBy: limit))
    opener.append(try other.record([3, 0, 0, 0, 1, 200, 7]))
    XCTAssertNil(try opener.next(including: TerminalUpdate.self))
    XCTAssertTrue(try opener.send(.takeControl, on: stream, sealedBy: limit))
  }

  func testNothingOfAClosedStreamIsReadAndItsNumberIsNotUsedAgain() throws {
    let pair = try SecurePair()
    let (closed, other) = (try open(pair), try open(pair))
    let limit = pair.clock.now + .seconds(15)
    XCTAssertTrue(try pair.device.send(.input(Data("a".utf8)), on: closed, sealedBy: limit))
    XCTAssertTrue(try pair.device.send(.input(Data("b".utf8)), on: other, sealedBy: limit))
    XCTAssertTrue(try pair.mac.send(.closed(.notAllowed), on: closed))
    XCTAssertTrue(try pair.mac.send(.screenEnd, on: closed))

    let arrived = try exchange(pair)
    XCTAssertEqual(arrived.requests.map(\.message), [.input(Data("b".utf8))])
    XCTAssertEqual(arrived.updates.map(\.message), [.closed(.notAllowed)])
    XCTAssertTrue(try pair.device.send(.clear, on: closed, sealedBy: limit))
    XCTAssertTrue(pair.device.takeOutput().isEmpty)
    let next = try XCTUnwrap(pair.device.openTerminal(allowedBy: hello("open_terminal")))
    XCTAssertFalse([closed, other].contains(next))
    assertFails(.rejected) { try pair.mac.acceptTerminal(self.request(closed)) }
  }

  func testAStreamIsClosedAtOnceEvenWithoutRoom() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    try fill(pair.mac, stream)
    XCTAssertTrue(try pair.mac.send(.closed(.tabClosed), on: stream))
    XCTAssertEqual(try exchange(pair).updates.last?.message, .closed(.tabClosed))
  }

  func testTerminalsLeaveRoomForContent() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    try fill(pair.mac, stream)
    XCTAssertTrue(pair.mac.isDelivered, "端末の中身は、本文の届いた数に入らない")
    let sent = pair.mac.takeOutput().count
    XCTAssertGreaterThan(sent, 48 << 10)
    try pair.mac.send(Data(count: 16 << 10))
    XCTAssertFalse(pair.mac.isDelivered)
    XCTAssertGreaterThan(pair.mac.takeOutput().count, 16 << 10, "確認を待たずに送る")
  }

  func testTerminalsWaitForTheContentHandedOverBefore() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    let content = Data(count: 200_000)
    try pair.mac.send(content)
    XCTAssertEqual(pair.mac.terminalRoom, 0)
    XCTAssertFalse(try pair.mac.send(.screenEnd, on: stream))
    XCTAssertEqual(try exchange(pair).contents, content)
    XCTAssertTrue(pair.mac.isDelivered)
    XCTAssertTrue(try pair.mac.send(.screenEnd, on: stream))
    XCTAssertEqual(try exchange(pair).updates.map(\.message), [.screenEnd])
  }

  func testBothSidesFullOfTerminalsAndContentKeepMoving() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(15)
    let size = 300_000
    var unsent = (toMac: size, toDevice: size)
    var arrived = (terminal: 0, content: 0)
    try pair.device.send(Data(count: size))
    try pair.mac.send(Data(count: size))
    for _ in 0..<50 where arrived.terminal + arrived.content < 4 * size {
      let received = try exchange(pair)
      arrived.content += received.contents.count
      for case .input(let bytes) in received.requests.map(\.message) {
        arrived.terminal += bytes.count
      }
      for case .output(let bytes) in received.updates.map(\.message) {
        arrived.terminal += bytes.count
      }
      let input = Data(count: min(pair.device.terminalRoom, unsent.toMac))
      XCTAssertTrue(try pair.device.send(.input(input), on: stream, sealedBy: limit))
      unsent.toMac -= input.count
      let output = Data(count: min(pair.mac.terminalRoom, unsent.toDevice))
      XCTAssertTrue(try pair.mac.send(.output(output), on: stream))
      unsent.toDevice -= output.count
    }
    XCTAssertEqual(arrived.terminal, 2 * size)
    XCTAssertEqual(arrived.content, 2 * size)
  }

  func testARequestIsNeverSealedAfterItsDeadline() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(2)
    pair.clock.advance(1.9)
    XCTAssertTrue(try pair.device.send(.input(Data("a".utf8)), on: stream, sealedBy: limit))
    pair.clock.advance(0.2)
    assertFails(.timedOut) {
      try pair.device.send(.input(Data("b".utf8)), on: stream, sealedBy: limit)
    }
    XCTAssertTrue(pair.device.takeOutput().isEmpty)
  }

  func testAPasteBeyondTheLimitEndsTheConnection() throws {
    let text = String(repeating: "a", count: 40_000)
    let allowed = TerminalLimits.pasteLength / 40_000
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(15)
    for end: TerminalRequest in [.pasteEnd, .pasteCancel] {
      for _ in 0..<allowed {
        XCTAssertTrue(try pair.device.send(.paste(text), on: stream, sealedBy: limit))
        try exchange(pair)
      }
      XCTAssertTrue(try pair.device.send(end, on: stream, sealedBy: limit))
      try exchange(pair)
    }

    let device = try RawDevice()
    try device.mac.acceptTerminal(request(TerminalStreamID(rawValue: 1)))
    for _ in 0..<allowed {
      device.mac.append(try device.record([3, 0, 0, 0, 1, 2] + Array(text.utf8)))
      XCTAssertNotNil(try device.mac.next(including: TerminalRequest.self))
    }
    device.mac.append(try device.record([3, 0, 0, 0, 1, 2] + Array(text.utf8)))
    assertFails(.rejected) { try device.mac.next(including: TerminalRequest.self) }
  }

  func testTheContentsDoNotAppearInTexts() {
    let text = "do not show"
    let request = TerminalRequest.paste(text)
    let update = TerminalUpdate.output(Data(text.utf8))
    let received = ReceivedTerminal(
      stream: TerminalStreamID(rawValue: 1), message: request, validUntil: .now)
    for value: Any in [request, update, received, Received.terminal(received)] {
      var dumped = ""
      Swift.dump(value, to: &dumped)
      for shown in ["\(value)", String(reflecting: value), dumped] {
        XCTAssertFalse(shown.contains(text) || shown.contains("11 bytes"), shown)
      }
    }
  }
}
