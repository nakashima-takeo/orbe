import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct RemoteMacsTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let mac = RegisteredMac.sample()
  let pushKeys = FakePushKeys()

  var tab: TabRef { TabRef(mac: mac.id, id: 1) }

  func makeLinks(_ link: FakeLink, registering new: FakeLink? = nil) -> RemoteLinks {
    RemoteLinks(
      makeKey: { Data(UUID().uuidString.utf8) }, key: { DeviceKey(publicKey: $0) { $0 } },
      open: { _, _ in link },
      register: { _, _, key async throws(RegistrationFailure) in
        try (new ?? link).register(key)
      })
  }

  func makeMacs(_ link: FakeLink, registering new: FakeLink? = nil) throws -> RemoteMacs {
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: mac.id)
    try store.save(mac)
    return RemoteMacs(
      folder: folder, links: makeLinks(link, registering: new), pushKeys: pushKeys.keys,
      retryInterval: .zero)
  }

  func registration(of mac: RegisteredMac) throws -> Registration {
    let info = RegistrationInfo(
      macId: mac.id, macName: mac.name, host: mac.host, port: mac.port, macKey: mac.macKey,
      secret: Data([2]), expiresAt: RemoteTimestamp(Date()))
    return Registration(macID: mac.id, macName: mac.name, code: try info.text())
  }

  func failure<Value>(_ work: () async throws(Failure) -> Value) async -> Failure? {
    do throws(Failure) {
      _ = try await work()
      return nil
    } catch { return error }
  }

  func said(_ text: String) -> Result<RemoteConversation, RequestFailure> {
    .success(
      RemoteConversation(
        prompt: nil, response: .init(text: text, truncated: false, answersPrompt: true)))
  }

  @Test("開いている間、行が変わったときとつなぎ直したときに読み直し、その間は前の中身を出しておく")
  func rereadsOnChange() async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    link.conversations = [said("1 回目"), said("2 回目"), said("3 回目")]
    let macs = try makeMacs(link)
    #expect(macs.conversation(of: tab) == .loading)
    let reading = Task { await macs.keepReading(.conversation(tab)) }
    await wait { macs.conversation(of: tab) == .loaded(Conversation(nil, "1 回目")) }
    link.replace([.row("done", at: 1)])
    await wait { macs.conversation(of: tab) == .loaded(Conversation(nil, "2 回目")) }
    link.status = .unreachable(.noResponse)
    await Task.yield()
    #expect(macs.conversation(of: tab) == .loaded(Conversation(nil, "2 回目")))
    await wait { macs.all[0].outage != nil }
    link.status = .connected
    await wait { macs.conversation(of: tab) == .loaded(Conversation(nil, "3 回目")) }
    #expect(link.reads == 3)
    reading.cancel()
    await reading.value
  }

  @Test("今は読めないと返ったら 3 回まで読み直し、それでも読めなければ、読めないことを示す", arguments: [3, 4])
  func retriesReading(failures: Int) async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    link.conversations =
      Array(repeating: .failure(.unavailable(message: "")), count: failures) + [said("応答")]
    let macs = try makeMacs(link)
    await macs.read(.conversation(tab))
    #expect(
      macs.conversation(of: tab) == (failures == 3 ? .loaded(Conversation(nil, "応答")) : .failed))
  }

  @Test("完了の会話を読めた後だけ、読んだ時点の完了を既読にする") func marksOnlyWhatWasRead() async throws {
    let done = RemoteState.Tab.row("done", at: 5)
    let link = FakeLink(mac, tabs: [done])
    link.conversations = [said("応答")]
    let macs = try makeMacs(link)
    macs.markRead(tab)
    await macs.read(.conversation(tab))
    macs.markRead(tab)
    await wait { !link.marks.isEmpty }
    #expect(
      link.marks == [MarkReadRequest(tabId: 1, stateChangedAt: try #require(done.stateChangedAt))])
    link.replace([.row("done", at: 9)])
    macs.markRead(tab)
    await Task.yield()
    #expect(link.marks.count == 1)
  }

  @Test(
    "答えた問い合わせは、Mac の一覧に残っていても出さない",
    arguments: [
      RemoteAnswerOutcome.accepted, .alreadyAnswered,
    ])
  func hidesAnsweredRequest(outcome: RemoteAnswerOutcome) async throws {
    let link = FakeLink(mac, tabs: [.row("waiting")], requests: [.permission("a")])
    link.outcome = outcome
    let macs = try makeMacs(link)
    #expect(macs.all[0].contents?.requests.count == 1)
    let receipt = try await macs.answer(RequestRef(mac: mac.id, id: "a"), with: .choice("allow"))
    #expect(receipt == (outcome == .accepted ? .accepted : .alreadyAnswered))
    #expect(macs.all[0].contents?.requests.isEmpty == true)
  }

  @Test("指示は、受け付ける状態のまま断られたときだけ同じ ID で 3 回まで送り直し、届くと直前の指示になる")
  func retriesInstruction() async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    link.replies =
      Array(repeating: .failure(.unavailable(message: "")), count: 3)
      + [.success(SendInstructionReply(outcome: .sent))]
    link.didInstruct = { [weak link] in link?.replace([.row("working", at: 2)]) }
    link.conversations = [said("応答")]
    let macs = try makeMacs(link)
    await macs.read(.conversation(tab))
    let attempt = UUID()
    #expect(try await macs.instruct(tab, "続けて", attempt: attempt) == .started)
    #expect(
      macs.conversation(of: tab)
        == .loaded(Conversation(prompt: Excerpt(text: "続けて"), isAwaitingResponse: true)))
    #expect(link.instructions.map(\.requestId) == Array(repeating: attempt, count: 4))
    link.replies = [.failure(.unavailable(message: ""))]
    await #expect(throws: Failure.unavailable) {
      _ = try await macs.instruct(tab, "続けて", attempt: UUID())
    }
    #expect(link.instructions.count == 5)
  }

  @Test(
    "バックグラウンドに回ると、送信中のものの結果を待ってから接続を切り、待つ間にフォアグラウンドへ戻っていれば切らない", arguments: [false, true])
  func suspendsAfterSending(returns: Bool) async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    link.replies = [.success(SendInstructionReply(outcome: .sent))]
    link.isSilent = true
    let macs = try makeMacs(link)
    macs.resume()
    let operation = Task { _ = try await macs.instruct(tab, "続けて", attempt: UUID()) }
    await wait { link.unanswered == 1 }
    let suspension = Task.immediate { await macs.suspend() }
    #expect(link.isActive)
    if returns { macs.resume() }
    link.isSilent = false
    link.replace([.row("working", at: 2)])
    try await operation.value
    guard await wait(until: { link.isActive == returns }) else { return }
    await suspension.value
    #expect(link.isActive == returns)
    macs.resume()
    #expect(link.isActive)
  }

  @Test("バックグラウンドで待てる時間のうちに結果が出ない指示と会話の開始は取り消し、答えだけを持ち越す")
  func cancelsInstructionsInBackground() async throws {
    let link = FakeLink(mac, tabs: [.row("idle")], requests: [.permission("a")])
    link.isSilent = true
    let macs = try makeMacs(link)
    macs.resume()
    let instruction = Task {
      await failure { () throws(Failure) in
        try await macs.instruct(tab, "続けて", attempt: UUID())
      }
    }
    let start = Task {
      await failure { () throws(Failure) in
        try await macs.start(
          in: WorkspaceRef(mac: mac.id, id: UUID()), from: nil, agent: "claude",
          prompt: "直して", attempt: UUID())
      }
    }
    let answer = Task {
      try await macs.answer(RequestRef(mac: mac.id, id: "a"), with: .choice("allow"))
    }
    await wait { link.unanswered == 3 }
    let suspension = Task.immediate { await macs.suspend() }
    suspension.cancel()
    guard await wait(until: { !link.isActive && link.unanswered == 1 }) else { return }
    #expect(await instruction.value == .noResponse)
    macs.resume()
    link.status = .connected
    #expect(await start.value == .unlisted)
    link.isSilent = false
    #expect(try await answer.value == .accepted)
  }

  @Test("届いたかもしれない指示は、送り直せなかったときも、送信できなかったとは示さない") func remembersUnansweredAttempt() async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    let offline = RequestFailure.unreachable(.noTailnet, wasSent: false)
    link.replies = [
      .failure(offline), .failure(.unreachable(.noResponse, wasSent: true)), .failure(offline),
      .failure(offline),
    ]
    let macs = try makeMacs(link)
    let (first, second) = (UUID(), UUID())
    var failures: [Failure?] = []
    for attempt in [first, first, first, second] {
      failures.append(
        await failure { () throws(Failure) in
          try await macs.instruct(tab, "続けて", attempt: attempt)
        })
    }
    #expect(
      failures == [
        .unreachable(.tailscaleOff), .noResponse, .noResponse, .unreachable(.tailscaleOff),
      ])
  }

  @Test("指示の送信と会話の開始が、動き出していないか、拒否されたか、結果が不明かを区別して返し、指示の結果が不明なときは会話を読み直す")
  func distinguishesOutcomes() async throws {
    let link = FakeLink(mac, tabs: [.row("idle")])
    link.conversations = [said("応答")]
    link.replies = [.notStarted, .failed, .unknown].map {
      .success(SendInstructionReply(outcome: $0, message: "理由"))
    }
    let macs = try makeMacs(link)
    #expect(
      try await macs.instruct(tab, "続けて", attempt: UUID()) == .notStarted(message: "理由"))
    for failure in [Failure.refused(reason: "理由"), .unconfirmed] {
      await #expect(throws: failure) {
        _ = try await macs.instruct(tab, "続けて", attempt: UUID())
      }
    }
    #expect(macs.conversation(of: tab) == .loaded(Conversation(nil, "応答")))

    func start(_ outcome: StartConversationReply.Outcome) async throws(Failure) -> StartResult {
      link.started = .success(
        StartConversationReply(outcome: outcome, tabId: 1, message: "理由"))
      return try await macs.start(
        in: WorkspaceRef(mac: mac.id, id: UUID()), from: nil, agent: "claude", prompt: "直して",
        attempt: UUID())
    }
    #expect(try await start(.started) == .opened(tab, .started))
    #expect(try await start(.notStarted) == .opened(tab, .notStarted(message: "理由")))
    await #expect(throws: Failure.refused(reason: "理由")) { try await start(.failed) }
    await #expect(throws: Failure.unconfirmed) { try await start(.unknown) }
  }

  @Test("登録し直すと、同じ鍵のまま前の接続を閉じて置き換え、応答を待っていた指示は送り直さずに会話の確認を求める")
  func replacesRegistration() async throws {
    let old = FakeLink(mac, tabs: [.row("idle")])
    old.isSilent = true
    var moved = mac
    moved.name = "書斎の Mac"
    let new = FakeLink(moved, tabs: [.row("idle")])
    let macs = try makeMacs(old, registering: new)
    let instruction = Task {
      await failure { () throws(Failure) in
        try await macs.instruct(tab, "続けて", attempt: UUID())
      }
    }
    await wait { old.unanswered == 1 }
    let registration = try macs.registration(from: try registration(of: moved).code)
    try await macs.register(registration, deviceName: "iPhone")
    #expect(new.registeredKeys == [Data([7])])
    #expect(macs.all.map(\.name) == ["書斎の Mac"])
    #expect(
      RegistrationStore(folder: folder).entries == [
        .init(id: mac.id, key: Data([7]), mac: moved)
      ])
    try #require(old.isClosed)
    #expect(await instruction.value == .unconfirmed)
    #expect(new.instructions.isEmpty)
  }

  @Test("応答が届かなかった登録は一覧に出さず、アプリを開き直した後の登録でも同じ鍵を送る") func reusesUnansweredKey() async throws {
    let link = FakeLink(mac)
    let registration = try registration(of: mac)
    let first = RemoteMacs(folder: folder, links: makeLinks(link))
    link.registrationFailure = .noResponse
    await #expect(throws: Registration.Failure.unreachable) {
      try await first.register(registration, deviceName: "iPhone")
    }
    #expect(first.all.isEmpty)
    let second = RemoteMacs(folder: folder, links: makeLinks(link))
    #expect(second.all.isEmpty)
    link.registrationFailure = nil
    try await second.register(registration, deviceName: "iPhone")
    #expect(second.all.map(\.id) == [mac.id])
    #expect(link.registeredKeys.count == 2)
    #expect(Set(link.registeredKeys).count == 1)
  }

  @Test("解除を保存できなければ、Mac に解除を送らず、接続と登録を残して、もう一度解除できる") func keepsUnsavedRemoval() async throws {
    let link = FakeLink(mac)
    let macs = try makeMacs(link)
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .notSaved)
    #expect(!link.isClosed)
    #expect(macs.all.map(\.id) == [mac.id])
    #expect(RegistrationStore(folder: folder).entries.map(\.id) == [mac.id])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .confirmed)
    #expect(link.isClosed)
    #expect(macs.all.isEmpty)
    #expect(RegistrationStore(folder: folder).entries.isEmpty)
  }
}

extension Conversation {
  fileprivate init(_ prompt: String?, _ response: String) {
    self.init(
      prompt: prompt.map { Excerpt(text: $0) },
      response: Response(text: Excerpt(text: response)))
  }
}
