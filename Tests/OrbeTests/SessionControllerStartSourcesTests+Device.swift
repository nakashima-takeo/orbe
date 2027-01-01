import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerStartSourcesTests {
  private final class Listing {
    let wire: WireClient
    private(set) var rows: [UUID: RemoteState.Start]
    private(set) var tabs: [Int: RemoteState.Tab]
    private(set) var moments: [Set<UUID?>] = []
    private let firstTabs: Set<Int>

    init(on wire: WireClient) throws {
      self.wire = wire
      let state = try decodeRemote(RemoteState.self, from: wire.call("watch_state")["result"])
      rows = Dictionary(uniqueKeysWithValues: state.starts.map { ($0.id, $0) })
      tabs = Dictionary(uniqueKeysWithValues: state.tabs.map { ($0.id, $0) })
      firstTabs = Set(tabs.keys)
    }

    // 次の変化は、前の変化を受け取ったことが Mac に届いてから送られる。
    func receive(until isReady: (Listing) -> Bool) throws {
      while !isReady(self) {
        let message = try XCTUnwrap(wire.nextResponse())
        let change = try decodeRemote(RemoteStateChange.self, from: message["params"])
        for id in change.starts.removed { rows[id] = nil }
        for id in change.tabs.removed { tabs[id] = nil }
        for row in change.starts.changed { rows[row.id] = row }
        for tab in change.tabs.changed { tabs[tab.id] = tab }
        let opened = tabs.values.filter { !firstTabs.contains($0.id) }
        moments.append(Set(opened.map(\.startId)).union(rows.keys.map(Optional.some)))
      }
    }
  }

  private func makeMac() -> RemoteMac {
    let mac = RemoteMac(server: .shared)
    addTeardownBlock { @MainActor in
      mac.stop()
      ControlServer.shared.target = nil
    }
    ControlServer.shared.target = session
    return mac
  }

  private func begin(
    _ source: String, from wire: WireClient
  ) throws -> StartConversationRequest {
    let request = StartConversationRequest(
      workspaceId: ids.main, agent: "claude", prompt: "直して", requestId: UUID(), source: source)
    let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))
    wire.send(["id": "start", "method": "start_conversation", "params": params])
    return request
  }

  private func result<Reply: Decodable>(_ id: String, on wire: WireClient) throws -> Reply {
    let response = try XCTUnwrap(wire.nextResponse())
    XCTAssertEqual(response["id"] as? String, id)
    return try decodeRemote(Reply.self, from: response["result"])
  }

  func testAStartIsListedAsARowOrATabFromTheRequestUntilItHasStarted() throws {
    try installHook(waitingAtGate)
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let listing = try Listing(on: mac.signIn(mac.register(RemoteDevice(name: "iPad"))))
    gitHub.issues = [.issue(12)]
    let request = try begin("issue:12", from: phone)
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    try listing.receive { $0.rows[request.requestId]?.title != nil }
    XCTAssertEqual(
      listing.rows[request.requestId],
      RemoteState.Start(
        startId: request.requestId, workspaceId: ids.main, agent: "claude", state: "starting",
        startedAt: RemoteTimestamp(RemoteMac.date), promptExcerpt: "直して", number: 12,
        title: "issue 12"))

    FileManager.default.createFile(atPath: gate, contents: nil)
    pumpMain(until: { session.workspaces[0].tabs.count == 3 }, timeout: 20, "タブが開かない")
    let tab = try XCTUnwrap(session.workspaces[0].tabs.first { ![1, 2].contains($0.id) })
    try listing.receive { $0.tabs[tab.id] != nil }
    XCTAssertEqual(listing.tabs[tab.id]?.startId, request.requestId)
    XCTAssertEqual(listing.rows[request.requestId]?.state, "starting")
    XCTAssertEqual(
      try phone.reply(
        to: "cancel_start", CancelStartRequest(startId: request.requestId, requestId: UUID())),
      CancelStartReply(outcome: .notFound), "タブが開いた後")

    setReportedState(tab, "working", command: "claude")
    let reply: StartConversationReply = try result("start", on: phone)
    XCTAssertEqual(reply, StartConversationReply(outcome: .started, tabId: tab.id))
    try listing.receive { $0.rows.isEmpty }
    XCTAssertEqual(listing.tabs[tab.id]?.startId, request.requestId)
    let moments = listing.moments.drop { $0.isEmpty }
    XCTAssertFalse(moments.isEmpty)
    XCTAssertTrue(moments.allSatisfy { $0 == [request.requestId] }, "\(moments)")
  }

  func testTheControlSocketDoesNotGetTheStarts() throws {
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let socket = ControlWire(target: nil)
    addTeardownBlock { socket.teardown() }
    ControlServer.shared.target = session
    _ = try socket.call("watch_state")
    _ = try begin("branch:missing", from: phone)
    pumpMain(
      until: { mac.access.requestLog.entries.first?.startReply?.outcome == .failed },
      timeout: 20, "失敗が記録されない")
    let failed: StartConversationReply = try result("start", on: phone)
    XCTAssertEqual(failed.outcome, .failed)
    nextTurn()
    socket.barrier()

    _ = try begin("branch:main", from: phone)
    pumpMain(until: { session.workspaces[0].tabs.count == 3 }, timeout: 20, "タブが開かない")
    nextTurn()
    let params = try XCTUnwrap(socket.nextResponse()?["params"] as? [String: Any])
    XCTAssertEqual(Set(params.keys), ["workspaces", "tabs", "requests"])
    let changed = (params["tabs"] as? [String: Any])?["changed"] as? [[String: Any]]
    XCTAssertEqual(changed?.contains { $0["startId"] != nil }, false)
    XCTAssertEqual(mac.access.requestLog.startIds.count, 2, "前提: デバイスの一覧には載っている")
    let another = ControlWire(sharingServerWith: socket)
    addTeardownBlock { another.teardown() }
    let state = try XCTUnwrap(another.call("watch_state")["result"] as? [String: Any])
    XCTAssertEqual(Set(state.keys), ["workspaces", "tabs", "requests", "seq"])
    let tabs = try XCTUnwrap(state["tabs"] as? [[String: Any]])
    XCTAssertEqual(tabs.filter { $0["startId"] != nil }.count, 0)
    setReportedState(
      try XCTUnwrap(session.workspaces[0].tabs.first { ![1, 2].contains($0.id) }), "working")
    let started: StartConversationReply = try result("start", on: phone)
    XCTAssertEqual(started.outcome, .started)
  }

  func testACancelledStartRemovesWhatWasMadeAndStaysListed() throws {
    try installHook(waitingAtGate)
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let request = try begin("remote:origin/feat", from: phone)
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    for id in ["cancel", "again"] {
      tablet.send([
        "id": id, "method": "cancel_start",
        "params": [
          "startId": request.requestId.uuidString, "requestId": UUID().uuidString,
        ],
      ])
    }
    let again: CancelStartReply = try result("again", on: tablet)
    XCTAssertEqual(again, CancelStartReply(outcome: .notFound), "止めている途中")
    pumpMain(until: { session.worktreeStarts.isEmpty }, timeout: 20, "止まらない")

    let cancelled: CancelStartReply = try result("cancel", on: tablet)
    XCTAssertEqual(cancelled, CancelStartReply(outcome: .cancelled))
    let reply: StartConversationReply = try result("start", on: phone)
    XCTAssertEqual(reply, StartConversationReply(outcome: .failed, message: "取り消しました。"))
    assertNothingWasMade("feat")
    let row = try XCTUnwrap(Listing(on: tablet).rows[request.requestId])
    XCTAssertEqual(row.state, "failed")
    XCTAssertEqual(row.message, "取り消しました。")
    XCTAssertEqual(
      try phone.reply(to: "get_start", StartRequest(startId: request.requestId)) as StartContent,
      StartContent(prompt: "直して", source: "remote:origin/feat"))
    XCTAssertEqual(
      try phone.reply(
        to: "cancel_start", CancelStartRequest(startId: request.requestId, requestId: UUID())),
      CancelStartReply(outcome: .notFound), "もう止まっている")
  }

  private func openTab(at folder: String) {
    XCTAssertNotNil(session.openTab(workspaceIndex: 1, cwd: folder, selection: .unselected))
  }

  private func assertKept(
    _ branch: String, _ reply: StartConversationReply?, _ reason: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(GitWorktreeRoot.branch(at: destination(branch)), branch, file: file, line: line)
    let path = try pathFromGit(destination(branch)) as NSString
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .failed,
        message: "\(reason)\n"
          + "作成した worktree を削除できませんでした: \(path.abbreviatingWithTildeInPath)\n"
          + "作成したブランチを削除できませんでした: \(branch)"), file: file, line: line)
  }

  func testAFolderWithATabIsKeptWhenItsCreationIsStopped() throws {
    try installHook(waitingAtGate)
    let run = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    openTab(at: destination("feat"))
    session.worktreeStarts.values.first?.cancel(.conversationStartStopped)
    pumpMain(until: { run.reply != nil }, timeout: 20, "結果が返らない")
    try assertKept("feat", run.reply, "取り消しました。")
  }

  func testAFolderWhoseTabOpensWhileItsRemovalWaitsIsKept() throws {
    try installHook(waitingAtGate)
    let run = try beginConversation(from: "remote:origin/feat")
    pumpMain(until: { hasReachedGate }, timeout: 20, "作成が始まらない")
    _ = try session.controlRemoveWorkspace(workspaceId: ids.main).get()
    let key = try repo.open().worktreeQueueKey
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(key) { _, done in leave = done }
    FileManager.default.createFile(atPath: gate, contents: nil)
    pumpMain(
      until: { leave != nil && GitWorktreeQueue.isBusy(key, at: destination("feat")) },
      timeout: 20, "片付けが番を待たない")
    XCTAssertNotNil(
      session.openTab(workspaceIndex: 0, cwd: destination("feat"), selection: .unselected))
    leave?()
    pumpMain(until: { run.reply != nil }, timeout: 20, "結果が返らない")
    try assertKept("feat", run.reply, "workspace が閉じられました。")
  }

  func testAWorktreeThatBecomesBusyBeforeItsTabOpensIsNotOpened() throws {
    let path = addWorktree("topic")
    let key = try repo.open().worktreeQueueKey
    var leave: (() -> Void)?
    defer { leave?() }
    let started = try session.controlStartConversation(
      StartConversationRequest(
        workspaceId: ids.main, agent: "claude", prompt: "直して", requestId: UUID(),
        source: "branch:topic"))
    var reply: StartConversationReply?
    Task {
      reply = await started.finish(
        .observing(setTitle: { _ in
          GitWorktreeQueue.enter(key, at: path) { _, done in leave = done }
        }))
    }
    pumpMain(until: { reply != nil }, timeout: 20, "結果が返らない")
    XCTAssertNotNil(leave, "前提: 使用中かを確かめた後に、列に並んだ")
    let shown = (try pathFromGit(path) as NSString).abbreviatingWithTildeInPath
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .failed,
        message: "worktree（\(shown)）を作成または削除しています。終わってから、もう一度始めてください。"))
    XCTAssertEqual(session.workspaces[0].tabs.map(\.id), [1, 2])
  }
}
