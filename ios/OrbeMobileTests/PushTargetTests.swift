import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

struct PushTargetTests {
  let macID = UUID()
  let workspace = UUID()

  func target(_ event: PushTarget.Event) -> PushTarget { PushTarget(mac: macID, event: event) }

  func mac(
    _ state: Mac.AgentState? = nil, at seconds: TimeInterval = 0,
    requests: [Mac.Request.ID] = [], link: Mac.Link = .connected
  ) -> Mac {
    let tab = Mac.Tab(
      id: 1, workspaceID: workspace, title: "タブ 1",
      activity: state.map {
        Mac.Activity(state: $0, changedAt: Date(timeIntervalSince1970: seconds))
      })
    return Mac(
      id: macID, name: "MacBook Pro", link: link,
      contents: Mac.Contents(
        tabs: [tab],
        requests: requests.map {
          Mac.Request(
            id: $0, owner: .tab(1), agent: "claude", heading: "ls",
            raisedAt: Date(timeIntervalSince1970: 0), isAnswerable: true)
        }))
  }

  @Test("一覧にない問い合わせ、待ちを終えたタブ、タブや状態がない完了は消去する")
  func endsWithSubject() {
    let request = target(.request("r-1", tab: 1))
    #expect(!request.isOver(in: [mac(.working, requests: ["r-1"])]))
    #expect(request.isOver(in: [mac(.waiting, requests: ["r-2"])]))
    #expect(!target(.waiting(1)).isOver(in: [mac(.waiting)]))
    #expect(target(.waiting(1)).isOver(in: [mac(.working)]))
    let at = Date(timeIntervalSince1970: 5)
    #expect(target(.done(1, at: at)).status(in: [mac()]) == .unmatched)
    #expect(target(.done(2, at: at)).status(in: [mac(.done(message: nil))]) == .unmatched)
  }

  @Test(
    "完了通知と一覧の時刻が一致するときは状態で既読を判定し、異なるときは新しい時刻を優先する",
    arguments: [
      (.working, .unmatched), (.waiting, .unmatched), (.idle, .read),
      (.done(message: "回答"), .ongoing),
    ] as [(Mac.AgentState, PushTarget.Status)])
  func matchesCompletionTime(state: Mac.AgentState, atSameTime: PushTarget.Status) {
    let notice = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let earlier = mac(state, at: 4)
    #expect(notice.status(in: [earlier]) == .ahead)
    #expect(!notice.isOver(in: [earlier]))
    #expect(notice.status(in: [mac(state, at: 5)]) == atSameTime)
    let later = mac(state, at: 6)
    #expect(notice.status(in: [later]) == .superseded)
    #expect(notice.isOver(in: [later]))
  }

  @Test("確かめられない通知は続いているものとし、登録の無い Mac の通知は終わったものとする") func keepsUnknown() {
    let events: [PushTarget.Event] = [.request("r-1", tab: 1), .waiting(1), .done(1)]
    for link in [Mac.Link.connecting, .unreachable(.noAnswer, lastConnected: nil)] {
      for event in events { #expect(!target(event).isOver(in: [mac(link: link)])) }
    }
    for event in [.jobWaiting(name: nil), .other(tab: 1)] as [PushTarget.Event] {
      #expect(!target(event).isOver(in: [mac()]))
      #expect(target(event).isOver(in: []))
    }
  }
}

extension PushReconciliation {
  mutating func nextCheck(sourceLocation: SourceLocation = #_sourceLocation) throws -> Check {
    let check = begin()
    return try #require(check, sourceLocation: sourceLocation)
  }

  mutating func reconcile(
    _ delivered: [String: PushTarget], in macs: [Mac],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> [String] {
    update(macs)
    let check = try nextCheck(sourceLocation: sourceLocation)
    return finish(check, delivered: delivered, in: macs)
  }
}

extension PushTargetTests {
  func foreground(_ macs: [Mac]) -> PushReconciliation {
    var checks = PushReconciliation()
    checks.setForeground((isActive: true, generation: 0))
    checks.update(macs)
    return checks
  }

  @Test(
    "一覧より先に届いた通知は別の Mac や同じ Mac の別の変更では消去せず、対象の反映後に終了を確認して消去する",
    arguments: [
      PushTarget.Event.request("r-1", tab: 1), .waiting(1),
      .done(1, at: Date(timeIntervalSince1970: 5)),
    ])
  func waitsForTargetMac(event: PushTarget.Event) throws {
    let notice = target(event)
    var other = Mac(id: UUID(), name: "Mac mini", link: .connecting, contents: .init())
    let current = mac()
    var checks = foreground([other, current])
    _ = try checks.reconcile([:], in: [other, current])

    other.link = .connected
    checks.update([other, current])
    let first = try checks.nextCheck()
    checks.willPresent("new", target: notice, in: [other, current])
    let ended = PushTarget(mac: other.id, event: .waiting(1))
    #expect(checks.finish(first, delivered: ["old": ended], in: [other, current]) == ["old"])
    #expect(checks.begin() == nil)

    other.contents = current.contents
    checks.update([other, current])
    let second = try checks.nextCheck()
    #expect(second.scope == .macs([other.id]))
    #expect(checks.finish(second, delivered: ["new": notice], in: [other, current]).isEmpty)

    let unrelated = [other, mac(requests: ["r-2"])]
    checks.update(unrelated)
    let third = try checks.nextCheck()
    #expect(third.scope == .macs([macID]))
    #expect(checks.finish(third, delivered: ["new": notice], in: unrelated).isEmpty)

    let ongoing: Mac
    if case .done = event {
      ongoing = mac(.done(message: nil), at: 5)
    } else {
      ongoing = mac(.waiting, requests: ["r-1"])
    }
    #expect(try checks.reconcile(["new": notice], in: [other, ongoing]).isEmpty)
    #expect(try checks.reconcile(["new": notice], in: [other, current]) == ["new"])
  }

  @Test("接続中の Mac を再登録すると、一覧が同じ場合も別のタブだけが変わった場合も、一覧にない問い合わせの通知を消去する", arguments: [false, true])
  @MainActor func rechecksAfterRegistration(otherTabChanged: Bool) async throws {
    let link = FakeLink(.sample(), tabs: [.row("waiting"), .row("idle", id: 2)])
    let replacement = FakeLink(
      link.mac, tabs: [.row("waiting"), .row(otherTabChanged ? "working" : "idle", id: 2)])
    let macs = try RemoteMacs.connected(to: link, registering: replacement)
    macs.resume()
    let notice = PushTarget(mac: link.mac.id, event: .request("a", tab: 1))
    var checks = foreground(macs.all)
    checks.willPresent("a", target: notice, in: macs.all)
    #expect(try checks.reconcile(["a": notice], in: macs.all).isEmpty)
    try await macs.register(registration(of: link.mac), deviceName: "iPhone")
    #expect(macs.all[link.mac.id]?.link == .connected)
    #expect(try checks.reconcile(["a": notice], in: macs.all) == ["a"])
  }

  @Test(
    "回答確定の前後に届いた問い合わせの通知を消去し、同じ Mac の一覧に未反映の別の問い合わせは残す",
    arguments: [RemoteAnswerOutcome.accepted, .alreadyAnswered], [true, false])
  @MainActor func hidesOnlyAnsweredRequest(reply: RemoteAnswerOutcome, listed: Bool) async throws {
    let requests: [RemoteRequest] = listed ? [.permission("a")] : []
    let link = FakeLink(.sample(), tabs: [.row("waiting")], requests: requests)
    link.outcome = reply
    let macs = try RemoteMacs.connected(to: link)
    let answered = PushTarget(mac: link.mac.id, event: .request("a", tab: 1))
    let pending = PushTarget(mac: link.mac.id, event: .request("b", tab: 2))
    var checks = foreground(macs.all)
    checks.willPresent("a", target: answered, in: macs.all)
    #expect(try checks.reconcile(["a": answered], in: macs.all).isEmpty)
    checks.willPresent("b", target: pending, in: macs.all)
    _ = try await macs.answer(RequestRef(mac: link.mac.id, id: "a"), with: .choice("allow"))
    checks.willPresent("late", target: answered, in: macs.all)
    let delivered = ["a": answered, "late": answered, "b": pending]
    #expect(try checks.reconcile(delivered, in: macs.all).sorted() == ["a", "late"])
  }

  @Test(
    "回答結果の受信直後に切断した場合も、回答または終了が確定した問い合わせの通知だけを消去する",
    arguments: [
      (.accepted, nil), (.alreadyAnswered, nil),
      (.notDelivered(.closed), .undelivered(.closed)),
      (.notDelivered(.agentEnded), .undelivered(.agentEnded)),
      (.notDelivered(.macOnly), .undelivered(.macOnly)), (.notDelivered(.notFound), .unconfirmed),
    ] as [(RemoteAnswerOutcome, Failure?)])
  @MainActor func resolvesRequestsAfterDisconnect(
    outcome: RemoteAnswerOutcome, failure: Failure?
  ) async throws {
    let link = FakeLink(.sample(), tabs: [.row("waiting")])
    link.outcome = outcome
    let macs = try RemoteMacs.connected(to: link)
    let request = RequestRef(mac: link.mac.id, id: "a")
    let delivered = [
      "a": PushTarget(mac: request.mac, event: .request(request.id, tab: 1)),
      "b": PushTarget(mac: request.mac, event: .request("b", tab: 1)),
    ]
    var checks = foreground(macs.all)
    for (id, target) in delivered { checks.willPresent(id, target: target, in: macs.all) }
    #expect(try checks.reconcile(delivered, in: macs.all).isEmpty)
    if let failure {
      await #expect(throws: failure) { try await macs.answer(request, with: .choice("allow")) }
    } else {
      _ = try await macs.answer(request, with: .choice("allow"))
    }
    link.status = .connecting
    let keepsBoth = failure == .undelivered(.macOnly) || failure == .unconfirmed
    #expect(try checks.reconcile(delivered, in: macs.all) == (keepsBoth ? [] : ["a"]))
  }

  @Test("前の完了が既読になって状態が消えても、先着した完了通知はその完了を既読にするまで残す")
  func keepsNextCompletion() throws {
    let previous = [mac(.done(message: nil), at: 4)]
    let next = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    var checks = foreground(previous)
    checks.willPresent("next", target: next, in: previous)
    let delivered = ["next": next]
    let unrelated = [mac(.done(message: nil), at: 4, requests: ["r-2"])]
    #expect(try checks.reconcile(delivered, in: unrelated).isEmpty)
    #expect(try checks.reconcile(delivered, in: [mac()]).isEmpty)
    #expect(try checks.reconcile(delivered, in: [mac(.done(message: nil), at: 5)]).isEmpty)
    #expect(try checks.reconcile(delivered, in: [mac()]) == ["next"])
  }

  @Test(
    "完了の差分を経ずに同時刻の既読・実行中または新しい完了を確認した時点で、保留した通知を消去する",
    arguments: [(Mac.AgentState.idle, 5.0), (.working, 5.0), (.done(message: nil), 6.0)])
  func resolvesCompletionWithoutDone(state: Mac.AgentState, at: TimeInterval) throws {
    let current = [mac()]
    let notice = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    var checks = foreground(current)
    checks.willPresent("done", target: notice, in: current)
    let delivered = ["done": notice]
    #expect(try checks.reconcile(delivered, in: current).isEmpty)
    #expect(try checks.reconcile(delivered, in: [mac(state, at: at)]) == ["done"])
  }

  @Test("照合の開始前に届いた完了通知は、時刻がある場合だけ消去を保留する")
  func defersEarlyCompletion() throws {
    let before = [mac(.working)]
    var checks = foreground(before)
    _ = try checks.reconcile([:], in: before)
    let current = [mac()]
    let timed = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let untimed = target(.done(2))
    checks.willPresent("timed", target: timed, in: current)
    checks.willPresent("untimed", target: untimed, in: current)
    let delivered = ["timed": timed, "untimed": untimed]
    #expect(try checks.reconcile(delivered, in: current) == ["untimed"])
  }

  @Test("前面受信で置換された既知通知は既読になるまで残し、不明通知は再照合せず旧スナップショットでも誤消去しない")
  func keepsReplacedAndUnknownNotifications() throws {
    let first = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let next = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    checks.willPresent("before-begin", target: nil, in: current)
    let initial = try checks.nextCheck()
    checks.willPresent("tab-1", target: next, in: current)
    checks.willPresent("unknown", target: nil, in: current)
    let delivered = [
      "tab-1": first, "tab-2": target(.done(2)), "unknown": target(.done(3)),
      "before-begin": target(.done(4)),
    ]
    #expect(checks.finish(initial, delivered: delivered, in: current) == ["tab-2"])
    #expect(checks.begin() == nil)
    let staleWithRead = [
      "tab-1": next, "unknown": target(.done(3)), "before-begin": target(.done(4)),
    ]
    #expect(try checks.reconcile(staleWithRead, in: [mac(.idle, at: 6)]) == ["tab-1"])
    #expect(checks.begin() == nil)
    checks.setForeground((isActive: true, generation: 1))
    #expect(
      try checks.reconcile(
        ["unknown": target(.done(3)), "before-begin": target(.done(4))],
        in: [mac(.idle, at: 6)]
      ).sorted() == ["before-begin", "unknown"])
  }

  @Test(
    "前面復帰後も未反映の通知は再接続まで残し、同じ識別子で置換された終了済みの通知は消去する",
    arguments: [
      PushTarget.Event.request("r-1", tab: 1), .waiting(1),
      .done(1, at: Date(timeIntervalSince1970: 5)), .done(2, at: Date(timeIntervalSince1970: 5)),
    ], [false, true])
  func defersReplacement(event: PushTarget.Event, replaced: Bool) throws {
    let notice = target(event)
    let current = [mac()]
    var checks = foreground(current)
    let first = try checks.nextCheck()
    checks.willPresent("new", target: notice, in: current)
    let delivered = ["new": notice]
    #expect(checks.finish(first, delivered: delivered, in: current).isEmpty)
    #expect(checks.begin() == nil)
    let updated = [mac(requests: ["r-2"])]
    #expect(try checks.reconcile(delivered, in: updated).isEmpty)
    checks.setForeground((isActive: true, generation: 1))
    let resumed = replaced ? ["new": target(.request("r-3", tab: 1))] : delivered
    #expect(try checks.reconcile(resumed, in: updated) == (replaced ? ["new"] : []))
    if replaced { return }
    let offline = [mac(requests: ["r-2"], link: .connecting)]
    #expect(try checks.reconcile(delivered, in: offline).isEmpty)
    #expect(try checks.reconcile(delivered, in: updated) == ["new"])
  }

  @Test("背面移行を観測する前に復帰しても、移行前の照合を破棄し、復帰後に全件を照合する", arguments: [false, true])
  @MainActor func invalidatesBackgroundCheck(finishesAfterReturn: Bool) async throws {
    let link = FakeLink(.sample(), tabs: [.row("done", at: 6), .row("idle", id: 2)])
    let macs = try RemoteMacs.connected(to: link)
    macs.resume()
    var checks = PushReconciliation()
    checks.setForeground(macs.foreground)
    let first = try checks.nextCheck()
    let old = PushTarget(mac: link.mac.id, event: .done(1, at: Date(timeIntervalSince1970: 5)))
    let next = PushTarget(mac: link.mac.id, event: .done(1, at: Date(timeIntervalSince1970: 6)))
    let pending = PushTarget(mac: link.mac.id, event: .request("a", tab: 1))
    let other = PushTarget(mac: link.mac.id, event: .request("b", tab: 1))
    checks.willPresent("pending", target: pending, in: macs.all)
    checks.willPresent("replaced", target: other, in: macs.all)
    link.isSilent = true
    defer { link.isSilent = false }
    link.replies = [.success(.init(outcome: .sent))]
    let tab = TabRef(mac: link.mac.id, id: 2)
    let sending = Task { try await macs.instruct(tab, "続けてください", attempt: UUID()) }
    await wait { link.instructions.first?.tabId == tab.id }
    let suspension = Task.immediate { await macs.suspend() }
    #expect(link.isActive)
    if !finishesAfterReturn {
      checks.setForeground(macs.foreground)
      #expect(checks.begin() == nil)
      #expect(checks.finish(first, delivered: ["tab": old], in: macs.all).isEmpty)
    }
    macs.resume()
    checks.setForeground(macs.foreground)
    let resumed = try checks.nextCheck()
    #expect(resumed.scope == .all)
    if finishesAfterReturn {
      #expect(checks.finish(first, delivered: ["tab": old], in: macs.all).isEmpty)
    }
    let delivered = ["tab": next, "pending": pending, "ended": other, "replaced": old]
    let ended = checks.finish(resumed, delivered: delivered, in: macs.all)
    #expect(ended.sorted() == ["ended", "replaced"])
    #expect(checks.begin() == nil)
    link.replace([.row("done", at: 6), .row("working", at: 7, id: 2)])
    link.isSilent = false
    _ = try await sending.value
    await suspension.value
    let afterSending = ["pending": pending, "replaced": other]
    #expect(try checks.reconcile(afterSending, in: macs.all) == ["replaced"])
    link.status = .connecting
    link.status = .connected
    #expect(try checks.reconcile(["pending": pending], in: macs.all) == ["pending"])
  }

  @Test("最後の Mac の登録解除を保存した時点で、Mac の応答を待たずに保留中の通知も消去する")
  @MainActor func removesLastMac() async throws {
    let link = FakeLink(.sample())
    let macs = try RemoteMacs.connected(to: link)
    macs.resume()
    #expect(macs.isInUse)
    var checks = foreground(macs.all)
    _ = try checks.reconcile([:], in: macs.all)
    let notice = PushTarget(mac: link.mac.id, event: .waiting(1))
    checks.willPresent("waiting", target: notice, in: macs.all)
    link.isSilent = true
    defer { link.isSilent = false }
    let removal = Task.immediate { await macs.unregister(link.mac.id) }
    #expect(macs.all.isEmpty)
    #expect(!macs.isInUse)
    checks.setForeground(macs.foreground)
    #expect(try checks.reconcile(["waiting": notice], in: macs.all) == ["waiting"])
    link.isSilent = false
    #expect(await removal.value == .confirmed)
  }
}
