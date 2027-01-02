import XCTest

@testable import OrbeRemoteWire

extension SecureChannelTerminalTests {
  func testBothSidesFullOfTerminalsAndContentKeepMoving() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(15)
    let size = 300_000
    var unsent = (content: size, input: size, output: size)
    var mixed = (toMac: 0, toDevice: 0)
    var arrived = Arrived()
    repeat {
      // 本文は少しずつ渡す。まとめて渡すと、本文を送り終えるまで端末の中身を送れない。
      let content = Data(count: min(10_000, unsent.content))
      try pair.device.send(content)
      try pair.mac.send(content)
      unsent.content -= content.count
      let input = Data(count: min(pair.device.terminalRoom, unsent.input))
      let output = Data(count: min(pair.mac.terminalRoom, unsent.output))
      if !pair.device.isDelivered, !input.isEmpty { mixed.toMac += 1 }
      if !pair.mac.isDelivered, !output.isEmpty { mixed.toDevice += 1 }
      XCTAssertTrue(
        try input.isEmpty || pair.device.send(.input(input), on: stream, sealedBy: limit))
      XCTAssertTrue(try output.isEmpty || pair.mac.send(.output(output), on: stream))
      unsent.input -= input.count
      unsent.output -= output.count
    } while try pass(pair, to: &arrived)

    XCTAssertEqual(arrived.contents.count, 2 * size)
    let inputs = arrived.requests.map {
      if case .input(let bytes) = $0.message { bytes.count } else { 0 }
    }
    let outputs = arrived.updates.map {
      if case .output(let bytes) = $0.message { bytes.count } else { 0 }
    }
    XCTAssertEqual(inputs.reduce(0, +), size)
    XCTAssertEqual(outputs.reduce(0, +), size)
    XCTAssertGreaterThan(mixed.toMac, 1, "本文の確認を待つ間に、端末の中身を送っていない")
    XCTAssertGreaterThan(mixed.toDevice, 1, "本文の確認を待つ間に、端末の中身を送っていない")
  }

  func testTerminalsUseWhatUnconfirmedContentLeaves() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    try pair.mac.send(Data(count: 32 << 10))
    let room = (32 << 10) - 5
    XCTAssertEqual(pair.mac.terminalRoom, room)
    XCTAssertFalse(try pair.mac.send(.output(Data(count: room + 1)), on: stream))
    XCTAssertTrue(try pair.mac.send(.output(Data(count: room)), on: stream))
    XCTAssertEqual(pair.mac.terminalRoom, 0)
  }

  func testAMessageTooLongForTheWindowIsRefused() throws {
    let longest = (48 << 10) - 5
    let pair = try SecurePair()
    let stream = try open(pair)
    XCTAssertTrue(try pair.mac.send(.output(Data(count: longest)), on: stream))
    try exchange(pair)
    assertFails(.tooMuchWaiting, "待っても送れない") {
      try pair.mac.send(.output(Data(count: longest + 1)), on: stream)
    }
  }

  func testARefusedStreamIsClosedForBothDirections() throws {
    let other = try RawDevice()
    let opener = other.mac
    let refused = try XCTUnwrap(opener.openTerminal(allowedBy: hello("open_terminal")))
    opener.discardTerminal(refused)
    _ = opener.takeOutput()
    XCTAssertTrue(
      try opener.send(.close, on: refused, sealedBy: .now + .seconds(15)), "送る側に残り続ける")
    XCTAssertTrue(opener.takeOutput().isEmpty)
    opener.append(try other.record([3, 0, 0, 0, 1, 132, 7]))
    XCTAssertNil(try opener.next(including: TerminalUpdate.self))
    XCTAssertEqual(try opener.contents(of: other.record([0, 7])), Data([7]))
  }

  func testATerminalRecordThatArrivesTooLateEndsTheConnection() throws {
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(60)
    XCTAssertTrue(try pair.device.send(.input(Data("a".utf8)), on: stream, sealedBy: limit))
    let late = pair.device.takeOutput()
    pair.clock.advance(20.1)
    pair.mac.append(late)
    assertFails(.timedOut) { try pair.mac.next(including: TerminalRequest.self) }
  }

  func testAPasteBeyondTheLimitEndsTheConnection() throws {
    let limitLength = 4 << 20
    let parts = stride(from: 0, to: limitLength, by: 40_000).map {
      String(repeating: "a", count: min(40_000, limitLength - $0))
    }
    let pair = try SecurePair()
    let stream = try open(pair)
    let limit = pair.clock.now + .seconds(15)
    for end: TerminalRequest? in [.pasteEnd, .pasteCancel, nil] {
      for part in parts {
        XCTAssertTrue(try pair.device.send(.paste(part), on: stream, sealedBy: limit))
        try exchange(pair)
      }
      if let end { XCTAssertTrue(try pair.device.send(end, on: stream, sealedBy: limit)) }
      try exchange(pair)
    }
    assertFails(.rejected) { try pair.device.send(.paste("a"), on: stream, sealedBy: limit) }

    let device = try RawDevice()
    try device.mac.acceptTerminal(request(TerminalStreamID(rawValue: 1)))
    for part in parts {
      device.mac.append(try device.record([3, 0, 0, 0, 1, 2] + Array(part.utf8)))
      XCTAssertNotNil(try device.mac.next(including: TerminalRequest.self))
    }
    device.mac.append(try device.record([3, 0, 0, 0, 1, 2, 0x61]))
    assertFails(.rejected) { try device.mac.next(including: TerminalRequest.self) }
  }
}
