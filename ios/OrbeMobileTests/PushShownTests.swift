import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing
import UserNotifications

@testable import OrbeMobile

@MainActor struct PushShownTests {
  enum Detour: CaseIterable {
    case endedRequest, cancelledSwipe
  }

  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let pushKeys = FakePushKeys()
  let link: FakeLink
  let macs: RemoteMacs
  let state: AppState
  let tab: TabRef
  let done: PushTarget

  init() throws {
    link = FakeLink(.sample(), tabs: [.row("waiting")], requests: [.permission("r-1")])
    macs = try .connected(to: link, folder: folder, pushKeys: pushKeys.keys)
    state = AppState(macs: macs)
    tab = TabRef(mac: link.mac.id, id: 1)
    done = PushTarget(mac: link.mac.id, event: .done(1))
    for id in ["r-0", "r-1", "r-2"] {
      link.contents[id] = RemoteRequestContent(
        requestId: id, permissionTitle: id,
        materials: [.init(kind: "text", text: id, truncated: false)],
        omittedMaterials: 0, choices: [.init(optionId: "allow", label: "許可", kind: "allow")])
    }
    link.conversations = [
      .success(
        RemoteConversation(
          prompt: nil, response: .init(text: "応答", truncated: false, answersPrompt: true)))
    ]
  }

  func read() async throws {
    for source in try #require(state.show()).sources { await macs.read(source) }
    state.show()
  }

  func finishOnMac(at seconds: TimeInterval = 1) {
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("done", at: seconds)], requests: [])
  }

  func shownRequest() -> String? {
    guard case .request(let request, _, nil) = state.show()?.body else { return nil }
    return request.id
  }

  @Test(
    "問い合わせを表示しているときに別の通知を押すと、見出しも中身も、押した通知のものに替わる",
    arguments: [.tab(SampleData.emitTab), .request(SampleData.emitRequest)] as [Subject],
    [
      (.request("gateway", tab: 4), .request(SampleData.gatewayRequest)),
      (.done(2), .tab(SampleData.docsTab)),
    ] as [(PushTarget.Event, Subject)])
  func replacesShownRequest(origin: Subject, pushed: (PushTarget.Event, Subject)) throws {
    let state = AppState.sample()
    state.open(.detail(origin))
    #expect(state.show() == (try state.detail(origin)))
    state.open(PushTarget(mac: SampleData.macBookPro, event: pushed.0))
    #expect(state.path == [.detail(pushed.1)])
    #expect(state.show() == (try state.detail(pushed.1)))
  }

  @Test("終了した問い合わせを表示しているタブで、その完了の通知を押すと、応答に替わる", arguments: [false, true])
  func replacesEndedRequest(isReturning: Bool) async throws {
    state.open(.detail(.tab(tab)))
    try await read()
    #expect(shownRequest() == "r-1")
    if isReturning { link.status = .connecting } else { finishOnMac() }
    state.show()
    #expect(state.presentationOptions(for: done) == [.banner, .list, .sound])
    state.open(done)
    if isReturning {
      #expect(shownRequest() == "r-1")
      finishOnMac()
      link.status = .connected
      await state.opening?.value
    }
    try await read()
    #expect(state.path == [.detail(.tab(tab))])
    #expect(
      state.show()?.body
        == .content(
          .conversation(Conversation(response: .init(text: Excerpt(text: "応答")))), .reply(tab)))
    #expect(state.presentationOptions(for: done) == [.list, .sound])
  }

  @Test("表示している問い合わせが続いていれば、同じ画面の通知を押しても、別の問い合わせに替えない")
  func keepsPendingRequest() async throws {
    state.open(.detail(.tab(tab)))
    try await read()
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("waiting")],
      requests: [.permission("r-0"), .permission("r-1")])
    await macs.read(.request(RequestRef(mac: tab.mac, id: "r-0")))
    state.open(PushTarget(mac: tab.mac, event: .waiting(1)))
    #expect(shownRequest() == "r-1")
  }

  @Test(
    "終了した問い合わせの通知を押した後も、一覧へ戻るスワイプを途中でやめた後も、表示中の問い合わせが終了したときに、別の問い合わせへ替えない",
    arguments: Detour.allCases)
  func keepsShownRequest(after detour: Detour) async throws {
    state.open(.detail(.tab(tab)))
    try await read()
    let content = macs.content(of: RequestRef(mac: tab.mac, id: "r-1"))
    switch detour {
    case .endedRequest: state.open(PushTarget(mac: tab.mac, event: .request("r-0", tab: 1)))
    case .cancelledSwipe:
      let route = state.path.removeLast()
      state.path.append(route)
    }
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("waiting")], requests: [.permission("r-2")])
    await macs.read(.request(RequestRef(mac: tab.mac, id: "r-2")))
    guard case .loaded(let content) = content else { throw NotRead() }
    // 画面は、中身が変わるまで shown を書き直さないので、show() を呼ばずに確かめる。
    #expect(
      state.shownDetail(of: .tab(tab))?.body
        == .request(RequestRef(mac: tab.mac, id: "r-1"), content, ending: "この問い合わせは終了しています"))
    state.path.removeLast()
    state.open(.detail(.tab(tab)))
    #expect(shownRequest() == "r-2", "一覧から開き直した")
  }

  @Test("会話を始めると、前に表示していた問い合わせを出さずに、その会話を出す") func showsStartedConversation() async throws {
    let state = AppState.sample()
    state.open(.detail(.tab(SampleData.emitTab)))
    state.show()
    state.path.removeLast()
    let workspace = try #require(state.sections.first?.id)
    state.openNewConversation(in: workspace)
    await state.start(.new(in: workspace), at: .folder, agent: "claude")
    guard case .detail(let started) = state.path.last else { throw NotRead() }
    #expect(state.shownDetail(of: started) == (try state.detail(started)))
  }

  @Test("完了のバナーを省くのは、その完了の応答を表示しているときだけ") func hidesBannerOnlyWithResponse() async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("done", at: 1), .row("done", at: 1, id: 2)], requests: [])
    state.open(.detail(.tab(tab)))
    state.show()
    #expect(state.presentationOptions(for: done) == banner, "読み込み終えていない")
    try await read()
    #expect(state.presentationOptions(for: done) == [.list, .sound])
    #expect(state.presentationOptions(for: PushTarget(mac: tab.mac, event: .done(2))) == banner)
    link.status = .connecting
    state.show()
    #expect(state.presentationOptions(for: done) == banner, "接続が切れ、新しい完了かどうかが分からない")
    link.status = .connected
    link.replace([.row("waiting", at: 2)])
    #expect(state.presentationOptions(for: PushTarget(mac: tab.mac, event: .waiting(1))) == banner)
    link.replace([.row("working", at: 2)])
    state.show()
    link.replace([.row("done", at: 3)])
    #expect(state.presentationOptions(for: done) == banner, "次の指示を実行している")
    link.replace([.row("idle", at: 3)])
    state.show()
    link.replace([.row("done", at: 4)])
    #expect(state.presentationOptions(for: done) == banner, "既読の表示中で新しい完了ではない")
  }

  @Test("表示中の完了より新しい通知はバナーを表示し、一覧より古い完了通知は非表示にする")
  func presentsCompletionInForeground() async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let at = Date(timeIntervalSince1970: 5)
    let failure = PushTarget(mac: tab.mac, event: .done(tab.id, at: at))
    let answer = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))
    finishOnMac(at: 5)
    #expect(state.presentationOptions(for: answer) == banner)
    #expect(state.presentationOptions(for: failure) == banner)
    finishOnMac(at: 6)
    #expect(state.presentationOptions(for: failure) == [])
    #expect(state.presentationOptions(for: done) == banner)
    #expect(
      state.presentationOptions(for: PushTarget(mac: tab.mac, event: .done(2, at: at))) == banner)
    state.open(.detail(.tab(tab)))
    try await read()
    #expect(state.presentationOptions(for: answer) == [.list, .sound])
    #expect(state.presentationOptions(for: failure) == [])
    let next = PushTarget(mac: tab.mac, event: .done(1, at: Date(timeIntervalSince1970: 7)))
    #expect(state.presentationOptions(for: next) == banner)
  }

  @Test("既読の回答と同時刻の完了は、応答を表示中なら見出しの更新前後とも通知しない", arguments: [true, false])
  func presentsReadCompletion(isLoaded: Bool) async throws {
    let answer = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 5)))
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("done", at: 5, kind: "harness")], requests: [])
    state.open(.detail(.tab(tab)))
    if isLoaded {
      try await read()
    } else {
      #expect(state.show()?.body == .content(.loading, .reply(tab)))
    }
    link.replace([.row("idle", at: 5, kind: "harness")])
    let expected: UNNotificationPresentationOptions = isLoaded ? [] : [.banner, .sound]
    #expect(state.shown?.detail.header.state == .done(message: nil))
    #expect(state.presentationOptions(for: answer) == expected)
    #expect(state.show()?.header.state == .idle)
    #expect(state.presentationOptions(for: answer) == expected)
    #expect(state.presentationOptions(for: done) == [.banner, .list, .sound])
    let next = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))
    #expect(state.presentationOptions(for: next) == [.banner, .list, .sound])
    state.path = []
    #expect(state.presentationOptions(for: answer) == [.banner, .sound])
    link.replace([.row("idle", at: 6, kind: "harness")])
    #expect(state.presentationOptions(for: answer) == [])
  }

  @Test(
    "回答が確定した問い合わせの前面通知は接続状態にかかわらず非表示にする",
    arguments: [RemoteAnswerOutcome.accepted, .alreadyAnswered])
  func suppressesAnsweredRequest(outcome: RemoteAnswerOutcome) async throws {
    link.outcome = outcome
    let answered = PushTarget(mac: tab.mac, event: .request("r-1", tab: tab.id))
    let pending = PushTarget(mac: tab.mac, event: .request("r-2", tab: tab.id))
    #expect(state.presentationOptions(for: answered) == [.banner, .list, .sound])
    _ = try await macs.answer(RequestRef(mac: tab.mac, id: "r-1"), with: .choice("allow"))
    #expect(state.presentationOptions(for: answered) == [])
    #expect(state.presentationOptions(for: pending) == [.banner, .list, .sound])
    link.status = .connecting
    #expect(state.presentationOptions(for: answered) == [])
    #expect(state.presentationOptions(for: pending) == [.banner, .list, .sound])
  }

  @Test(
    "回答が届かなかった場合は一覧の問い合わせを維持し、終了が確定した場合だけ前面通知を非表示にする",
    arguments: [
      (RemoteAnswerOutcome.UndeliveredReason.closed, true), (.agentEnded, true),
      (.macOnly, false), (.notFound, false),
    ])
  func presentsUndeliveredRequest(reason: RemoteAnswerOutcome.UndeliveredReason, ended: Bool) async
  {
    link.outcome = .notDelivered(reason)
    let request = RequestRef(mac: tab.mac, id: "r-1")
    let target = PushTarget(mac: tab.mac, event: .request(request.id, tab: tab.id))
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let expected: UNNotificationPresentationOptions = ended ? [] : banner
    #expect(state.presentationOptions(for: target) == banner)
    await #expect(throws: Failure.self) { try await macs.answer(request, with: .choice("allow")) }
    #expect(macs.all[tab.mac]?.contents?.requests.map(\.id) == [request.id])
    #expect(state.presentationOptions(for: target) == expected)
    finishOnMac()
    #expect(state.presentationOptions(for: target) == expected)
    link.status = .connecting
    #expect(state.presentationOptions(for: target) == expected)
  }

  @Test("登録解除の保存に失敗した場合は通知を表示し、保存後は Mac の応答を待たずに非表示にする")
  func suppressesNotificationsAfterSavingRemoval() async throws {
    macs.receive(pushToken: "a1b2")
    let key = try #require(pushKeys[tab.mac]).rawRepresentation
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(await macs.unregister(tab.mac) == .notSaved)
    #expect(state.presentationOptions(for: done) == [.banner, .list, .sound])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    link.isSilent = true
    let removal = Task.immediate { await macs.unregister(tab.mac) }
    #expect(state.presentationOptions(for: done) == [])
    #expect(pushKeys[tab.mac]?.rawRepresentation == key)
    link.isSilent = false
    #expect(await removal.value == .confirmed)
    #expect(pushKeys[tab.mac] == nil)
  }

  @Test("未接続の Mac からの前面通知は登録中なら表示し、登録解除後は表示しない")
  func suppressesUnregisteredMac() async {
    link.status = .connecting
    #expect(state.presentationOptions(for: done) == [.banner, .list, .sound])
    link.status = .unreachable(.noResponse)
    #expect(state.presentationOptions(for: done) == [.banner, .list, .sound])
    link.unregisters = false
    #expect(await macs.unregister(tab.mac) == .unconfirmed)
    #expect(state.presentationOptions(for: done) == [])
  }

  @Test("状態の欠落、未接続、時刻の欠落、復号失敗で既読を確認できない完了は通知センターに残す")
  func keepsUnconfirmedCompletion() throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let at = Date(timeIntervalSince1970: 5)
    let answer = PushTarget(mac: tab.mac, event: .done(tab.id, at: at))
    link.replace([.row(nil, kind: "harness")])
    #expect(state.presentationOptions(for: answer) == banner)
    link.replace([.row("idle", at: 5, kind: "harness")])
    link.status = .connecting
    #expect(state.presentationOptions(for: answer) == banner)
    link.status = .connected
    #expect(state.presentationOptions(for: done) == banner)
    let details = try SealedPushDetails(
      PushDetails(macName: "Mac", workspace: "main", stateChangedAt: RemoteTimestamp(at)),
      from: tab.mac, to: PushKeys.Key().publicKey.compressedRepresentation)
    let push = PushSubject(macId: tab.mac, kind: .done, tabId: tab.id, details: details)
    let keys = FakePushKeys()
    keys[tab.mac] = PushKeys.Key()
    #expect(state.presentationOptions(for: PushTarget(push, with: keys.keys)) == banner)
  }

  @Test("通知を押して会話から離れると、読んだ完了を既読にする") func marksLeftConversation() {
    let state = AppState.sample()
    state.open(.detail(.tab(SampleData.docsTab)))
    state.open(PushTarget(mac: SampleData.macBookPro, event: .request("gateway", tab: 4)))
    #expect(state.macs.all.tab(SampleData.docsTab)?.activity?.state == .idle)
  }
}

extension PushShownTests {
  @Test("ハーネス信頼確認の失敗理由を表示中は同一失敗のバナーを省き、未確認見出し付きや別時刻、空会話では表示する")
  func hidesBannerWhileShowingHarnessTrustConfirmationReason() async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "not_started",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "信頼していないリポジトリです。", stateChangedAt: at)
    let sameFailure = PushTarget(
      mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 5)))
    let laterFailure = PushTarget(
      mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))

    link.state = RemoteState(
      workspaces: [.sample], tabs: [failure], requests: [], starts: [startRow])
    state.open(.detail(.start(startRef)))
    state.show()
    #expect(state.presentationOptions(for: sameFailure) == [.list, .sound])
    #expect(state.presentationOptions(for: laterFailure) == banner)

    var cleared = RemoteState.Tab.row(nil, kind: "harness")
    cleared.startId = startID
    link.replace([cleared], starts: [startRow])
    state.path = []
    state.open(.detail(.start(startRef)))
    state.show()
    #expect(state.presentationOptions(for: sameFailure) == banner)

    link.conversations = [.success(.init(prompt: nil, response: nil))]
    link.replace([.row("done", at: 6, kind: "harness")])
    state.path = []
    state.open(.detail(.tab(tab)))
    try await read()
    #expect(state.presentationOptions(for: laterFailure) == banner)
  }

  @Test("一覧が終了状態へ更新された直後は、画面の再描画前に届いた完了通知でもバナーを表示する")
  func showsBannerWhenEndedBeforeScreenRefresh() async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "not_started",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "信頼していないリポジトリです。", stateChangedAt: at)
    let laterFailure = PushTarget(
      mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))

    link.state = RemoteState(
      workspaces: [.sample], tabs: [failure], requests: [], starts: [startRow])
    state.open(.detail(.start(startRef)))
    state.show()
    var cleared = RemoteState.Tab.row(nil, kind: "harness")
    cleared.startId = startID
    link.replace([cleared], starts: [startRow])
    #expect(state.presentationOptions(for: laterFailure) == banner)

    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("done", at: 5)], requests: [])
    state.path = []
    state.open(.detail(.tab(tab)))
    try await read()
    link.replace([.row("idle", at: 5)])
    #expect(state.presentationOptions(for: done) == banner)
    link.replace([.row("working", at: 6)])
    #expect(state.presentationOptions(for: done) == banner)
  }
}

private struct NotRead: Error {}
