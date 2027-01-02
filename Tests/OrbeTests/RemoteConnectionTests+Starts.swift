import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  private func failToStart(
    _ request: StartConversationRequest, on mac: RemoteMac, from wire: WireClient
  ) throws {
    mac.target.startOutcome = { StartConversationReply(outcome: .failed, message: "理由") }
    try wire.accepts("start_conversation", request)
  }

  func testEveryDeviceSeesReadsAndDismissesAStart() throws {
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    var request = startRequest()
    request.source = "issue:12"
    try failToStart(request, on: mac, from: phone)
    let row: [String: Any] = [
      "startId": request.requestId.uuidString, "workspaceId": request.workspaceId.uuidString,
      "agent": "claude", "state": "failed", "startedAt": "2026-12-31T05:12:30.123Z",
      "promptExcerpt": "直して", "number": 12, "message": "理由",
    ]
    let state = try XCTUnwrap(tablet.call("watch_state")["result"] as? [String: Any])
    XCTAssertEqual(state["starts"] as? NSArray, [row])

    let sent = StartRequest(startId: request.requestId)
    XCTAssertEqual(
      try phone.reply(to: "get_start", sent) as StartContent,
      StartContent(prompt: "直して", source: "issue:12"))
    for _ in 0..<2 {
      XCTAssertEqual(
        try phone.reply(to: "dismiss_start", sent), DismissStartReply(outcome: .dismissed))
    }
    let change = try decodeRemote(RemoteStateChange.self, from: tablet.nextResponse()?["params"])
    XCTAssertEqual(change.starts, .init(changed: [], removed: [request.requestId]))
    try phone.refuses("get_start", sent, with: -32004)
  }

  func testDismissingAFailedOrNotStartedStartNotifiesTargetOnlyOnceWithTabAndTimestamp() throws {
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let failedAt = RemoteTimestamp(RemoteMac.date + 5)
    let blockedAt = RemoteTimestamp(RemoteMac.date + 8)

    for (reply, expected) in [
      (
        StartConversationReply(
          outcome: .failed, tabId: 7, message: "理由", stateChangedAt: failedAt),
        FakeControlTarget.DismissedStart(tabId: 7, stateChangedAt: failedAt)
      ),
      (
        StartConversationReply(
          outcome: .notStarted, tabId: 9, message: "信頼確認", stateChangedAt: blockedAt),
        FakeControlTarget.DismissedStart(tabId: 9, stateChangedAt: blockedAt)
      ),
    ] {
      let req = startRequest()
      mac.target.startOutcome = { reply }
      try phone.accepts("start_conversation", req)
      let sent = StartRequest(startId: req.requestId)
      for _ in 0..<2 {
        XCTAssertEqual(
          try phone.reply(to: "dismiss_start", sent), DismissStartReply(outcome: .dismissed))
      }
      XCTAssertEqual(mac.target.dismissedStarts.last, expected)
    }
    let expected = [
      FakeControlTarget.DismissedStart(tabId: 7, stateChangedAt: failedAt),
      FakeControlTarget.DismissedStart(tabId: 9, stateChangedAt: blockedAt),
    ]
    XCTAssertEqual(mac.target.dismissedStarts, expected)

    for reply in [
      StartConversationReply(outcome: .failed, tabId: 7, message: "時刻なし"),
      StartConversationReply(outcome: .notStarted, tabId: 9, message: "時刻なし"),
      StartConversationReply(outcome: .failed, message: "タブなし", stateChangedAt: failedAt),
      StartConversationReply(outcome: .notStarted, message: "タブなし", stateChangedAt: blockedAt),
      StartConversationReply(outcome: .unknown, tabId: 7, stateChangedAt: failedAt),
    ] {
      let req = startRequest()
      mac.target.startOutcome = { reply }
      try phone.accepts("start_conversation", req)
      XCTAssertEqual(
        try phone.reply(to: "dismiss_start", StartRequest(startId: req.requestId)),
        DismissStartReply(outcome: .dismissed))
    }
    XCTAssertEqual(mac.target.dismissedStarts, expected)
  }

  func testACancellationSentAgainGetsTheFirstReply() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let request = CancelStartRequest(startId: UUID(), requestId: UUID())
    for _ in 0..<2 {
      XCTAssertEqual(
        try wire.reply(to: "cancel_start", request), CancelStartReply(outcome: .cancelled))
    }
    XCTAssertEqual(mac.target.cancelledStarts, [request.startId])
  }

  func testADismissalThatCannotBeRunAnyMoreIsNotRun() throws {
    for interruption in Interruption.all {
      let mac = makeMac()
      mac.target.onRemoteStateBuilt = { interruption.interrupt(mac) }
      let device = try mac.register()
      let wire = try mac.signIn(device)
      _ = try mac.register(RemoteDevice(name: "iPad"))
      let request = startRequest()
      try failToStart(request, on: mac, from: wire)
      try interruption.prepare(mac, device)
      wire.sendRaw(
        Data(
          (#"{"id":1,"method":"\#(interruption.verb)"}"# + "\n"
            + #"{"id":2,"method":"dismiss_start","params":"#
            + #"{"startId":"\#(request.requestId.uuidString)"}}"# + "\n").utf8))
      wire.waitForDisconnect()
      nextTurn()
      XCTAssertTrue(
        mac.access.requestLog.startIds.contains(request.requestId), interruption.label)
    }
  }

  func testTheStartsOfARemovedDeviceStayUntilTheLastDeviceIsRemoved() throws {
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let request = startRequest()
    try failToStart(request, on: mac, from: phone)
    try phone.accepts("unregister")
    try tablet.accepts("get_start", StartRequest(startId: request.requestId))
    let prompts = mac.file.directory.appendingPathComponent(RemoteStartPrompts.folderName)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: prompts.path),
      [request.requestId.uuidString])

    try tablet.accepts("unregister")
    pumpMain(until: { mac.access.requestLog.entries.isEmpty }, "記録が残る")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: prompts.path), [])
  }

  func testTheStartsStayWhenTheOnlyDeviceRegistersAgain() throws {
    let mac = makeMac()
    let device = try mac.register()
    let request = startRequest()
    try failToStart(request, on: mac, from: mac.signIn(device))
    _ = try mac.propose(device, with: mac.offer())
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    try mac.approve()
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertNotNil(mac.access.offer?.saveFailure, "前提: 保存できていない")
    let sent = StartRequest(startId: request.requestId)
    try mac.signIn(device).accepts("get_start", sent)
    try mac.signIn(mac.register(device)).accepts("get_start", sent)
  }

  func testTheStartsAreRemovedOnlyWhenOrbeOpensWithoutARegistration() throws {
    let macId = UUID()
    let endings: [(String, () -> RemoteMac)] = [
      ("状態フォルダを写した別の Mac", { self.makeMac() }),
      (
        "使えない Mac の鍵",
        {
          self.makeMac(
            id: .success(macId), checkMacKey: { _ in throw CocoaError(.featureUnsupported) })
        }
      ),
    ]
    for (label, open) in endings {
      let first = makeMac(id: .success(macId))
      let request = startRequest()
      try failToStart(request, on: first, from: first.signIn(first.register()))
      first.stop()
      let directory = first.file.directory
      let prompts = directory.appendingPathComponent(RemoteStartPrompts.folderName)
      func assertKept(_ kept: [UUID], openedBy open: () -> RemoteMac, _ message: String) throws {
        open().stop()
        XCTAssertEqual(
          try FileManager.default.contentsOfDirectory(atPath: prompts.path),
          kept.map(\.uuidString), message)
        XCTAssertEqual(
          RemoteRequestLog(directory: directory).entries.map(\.key.requestId), kept, message)
      }
      try assertKept(
        [request.requestId], openedBy: { makeMac(id: .success(macId)) }, "同じ Mac")
      try assertKept(
        [request.requestId], openedBy: { makeMac(id: .failure(POSIXError(.EIO))) },
        "Mac ID を算出できない")
      try assertKept([], openedBy: open, label)
    }
  }
}
