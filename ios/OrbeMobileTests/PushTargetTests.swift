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

  @Test("届いた通知を、問い合わせ・タブの待ちと完了・開けないジョブの確認待ち・知らない種類に分ける") func readsSubject() throws {
    let keys = FakePushKeys()
    let key = PushKeys.Key()
    keys[macID] = key
    let details = try SealedPushDetails(
      PushDetails(
        macName: "", workspace: "", job: .init(jobId: "nightly", name: "夜間テスト")),
      from: macID, to: key.publicKey.compressedRepresentation)
    func event(
      _ kind: PushSubject.Kind, tab: Int? = nil, request: String? = nil, as name: String? = nil
    ) -> PushTarget.Event {
      var push = PushSubject(
        macId: macID, kind: kind, tabId: tab, requestId: request, details: details)
      if let name { push.kind = name }
      return PushTarget(push, with: keys.keys).event
    }
    #expect(event(.waiting, tab: 1, request: "r-1") == .request("r-1", tab: 1))
    #expect(event(.jobWaiting, request: "r-1") == .request("r-1", tab: nil))
    #expect(event(.waiting, tab: 1) == .waiting(1))
    #expect(event(.done, tab: 1) == .done(1))
    #expect(event(.jobWaiting) == .jobWaiting(name: "夜間テスト"))
    #expect(event(.done, tab: 1, as: "paused") == .other(tab: 1))
    keys[macID] = nil
    #expect(event(.jobWaiting) == .jobWaiting(name: nil))
  }

  @Test("通知を押したときはジョブ名が必要な場合だけ鍵を読み、鍵の欠落時やロック中も ID から遷移先を決める", arguments: [false, true])
  func openingTarget(isLocked: Bool) throws {
    let keys = FakePushKeys()
    let key = PushKeys.Key()
    keys[macID] = key
    let time = RemoteTimestamp(Date(timeIntervalSince1970: 5))
    let details = try SealedPushDetails(
      PushDetails(
        macName: "Mac", workspace: "main", job: .init(jobId: "nightly", name: "夜間テスト"),
        stateChangedAt: time),
      from: macID, to: key.publicKey.compressedRepresentation)
    let job = PushSubject(macId: macID, kind: .jobWaiting, details: details)
    #expect(
      PushTarget(job, with: keys.keys, forOpening: true) == target(.jobWaiting(name: "夜間テスト")))
    if isLocked { keys.isLocked = true } else { keys[macID] = nil }
    #expect(PushTarget(job, with: keys.keys, forOpening: true) == target(.jobWaiting(name: nil)))
    var routingKeys = keys.keys
    routingKeys.read = { id in
      Issue.record("ID で遷移先が決まる通知で鍵を読み取りました")
      return try keys.keys.read(id)
    }
    var push = PushSubject(macId: macID, kind: .done, tabId: 1, details: details)
    #expect(PushTarget(push, with: routingKeys, forOpening: true) == target(.done(1)))
    push.kind = PushSubject.Kind.waiting.rawValue
    #expect(PushTarget(push, with: routingKeys, forOpening: true) == target(.waiting(1)))
    push.kind = "paused"
    #expect(PushTarget(push, with: routingKeys, forOpening: true) == target(.other(tab: 1)))
    push.requestId = "r-1"
    #expect(
      PushTarget(push, with: routingKeys, forOpening: true) == target(.request("r-1", tab: 1)))
  }

  @Test("一覧にない問い合わせ、待ちを終えたタブ、タブや状態がない完了は消去する")
  func endsWithSubject() {
    let request = target(.request("r-1", tab: 1))
    #expect(!request.isOver(in: [mac(.working, requests: ["r-1"])]))
    #expect(request.isOver(in: [mac(.waiting, requests: ["r-2"])]))
    #expect(!target(.waiting(1)).isOver(in: [mac(.waiting)]))
    #expect(target(.waiting(1)).isOver(in: [mac(.working)]))
    let at = Date(timeIntervalSince1970: 5)
    #expect(target(.done(1, at: at)).status(in: [mac()]) == .ended)
    #expect(target(.done(2, at: at)).status(in: [mac(.done(message: nil))]) == .ended)
  }

  @Test(
    "完了通知と一覧の時刻が一致するときは状態で既読を判定し、異なるときは新しい時刻を優先する",
    arguments: [
      (.working, .ended), (.waiting, .ended), (.idle, .read), (.done(message: "回答"), .ongoing),
    ] as [(Mac.AgentState, PushTarget.Status)])
  func matchesCompletionTime(state: Mac.AgentState, atSameTime: PushTarget.Status) {
    let notice = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    #expect(notice.status(in: [mac(state, at: 4)]) == .ongoing)
    #expect(notice.status(in: [mac(state, at: 5)]) == atSameTime)
    let later = mac(state, at: 6)
    #expect(notice.status(in: [later]) == .superseded)
    #expect(notice.isOver(in: [later]))
  }

  @Test("完了時刻を復号して一覧と照合し、時刻の欠落時と復号失敗時は状態で判定する")
  func decryptsCompletionTime() throws {
    let keys = FakePushKeys()
    let key = PushKeys.Key()
    keys[macID] = key
    func notice(at time: RemoteTimestamp?) throws -> PushTarget {
      let details = try SealedPushDetails(
        PushDetails(macName: "Mac", workspace: "main", stateChangedAt: time),
        from: macID, to: key.publicKey.compressedRepresentation)
      return PushTarget(
        PushSubject(macId: macID, kind: .done, tabId: 1, details: details), with: keys.keys)
    }
    let time = RemoteTimestamp(Date(timeIntervalSince1970: 5))
    let failure = try notice(at: time)
    let answer = mac(.done(message: "回答"), at: 6)
    #expect(failure.event == .done(1, at: time.date))
    #expect(failure.status(in: [answer]) == .superseded)
    let missing = try notice(at: nil)
    keys[macID] = PushKeys.Key()
    for fallback in [missing, try notice(at: time)] {
      #expect(fallback.event == .done(1))
      #expect(fallback.status(in: [answer]) == .ongoing)
      for state in [Mac.AgentState.working, .waiting, .idle] {
        #expect(fallback.status(in: [mac(state, at: 5)]) == .ended)
      }
    }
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

private extension PushReconciliation {
  mutating func nextCheck(sourceLocation: SourceLocation = #_sourceLocation) throws -> Check {
    let check = begin()
    return try #require(check, sourceLocation: sourceLocation)
  }
}

extension PushTargetTests {
  private func foreground(_ macs: [Mac]) -> PushReconciliation {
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
    let initial = try checks.nextCheck()
    _ = checks.finish(initial, delivered: [:], in: [other, current])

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
    checks.update([other, ongoing])
    let reflected = try checks.nextCheck()
    #expect(checks.finish(reflected, delivered: ["new": notice], in: [other, ongoing]).isEmpty)
    checks.update([other, current])
    let last = try checks.nextCheck()
    #expect(checks.finish(last, delivered: ["new": notice], in: [other, current]) == ["new"])
  }

  @Test("回答した問い合わせを端末で隠すと、その通知だけを消去し、同じ Mac の一覧に未反映の通知は残す")
  @MainActor func hidesOnlyAnsweredRequest() async throws {
    let link = FakeLink(.sample(), tabs: [.row("waiting")], requests: [.permission("a")])
    let macs = try RemoteMacs.connected(to: link)
    let received = link.state
    let answered = PushTarget(mac: link.mac.id, event: .request("a", tab: 1))
    let pending = PushTarget(mac: link.mac.id, event: .request("b", tab: 2))
    var checks = foreground(macs.all)
    let first = try checks.nextCheck()
    #expect(checks.finish(first, delivered: ["a": answered], in: macs.all).isEmpty)
    checks.willPresent("b", target: pending, in: macs.all)
    _ = try await macs.answer(RequestRef(mac: link.mac.id, id: "a"), with: .choice("allow"))
    #expect(link.state == received)
    checks.update(macs.all)
    let check = try checks.nextCheck()
    let delivered = ["a": answered, "b": pending]
    #expect(checks.finish(check, delivered: delivered, in: macs.all) == ["a"])
  }

  @Test("照合の開始前に届いた完了通知は、時刻がある場合だけ消去を保留する")
  func defersEarlyCompletion() throws {
    let before = [mac(.working)]
    var checks = foreground(before)
    let initial = try checks.nextCheck()
    _ = checks.finish(initial, delivered: [:], in: before)
    let current = [mac()]
    let timed = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let untimed = target(.done(2))
    checks.willPresent("timed", target: timed, in: current)
    checks.willPresent("untimed", target: untimed, in: current)
    checks.update(current)
    let check = try checks.nextCheck()
    let delivered = ["timed": timed, "untimed": untimed]
    #expect(checks.finish(check, delivered: delivered, in: current) == ["untimed"])
  }

  @Test("前面受信と消去候補が重なった識別子だけを再照合し、置換後の回答は既読になるまで残す")
  func rechecksReplacedNotification() throws {
    let first = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let next = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    let initial = try checks.nextCheck()
    checks.willPresent("tab-1", target: next, in: current)
    checks.willPresent("request", target: target(.request("r-1", tab: 1)), in: current)
    let delivered = ["tab-1": first, "tab-2": target(.done(2))]
    #expect(checks.finish(initial, delivered: delivered, in: current) == ["tab-2"])
    let recheck = try checks.nextCheck()
    #expect(recheck.scope == .identifiers(["tab-1"]))
    let updated = ["tab-1": next, "tab-3": target(.done(3))]
    #expect(checks.finish(recheck, delivered: updated, in: current).isEmpty)
    #expect(checks.begin() == nil)
    let read = [mac(.idle, at: 6)]
    checks.update(read)
    let last = try checks.nextCheck()
    #expect(checks.finish(last, delivered: ["tab-1": next], in: read) == ["tab-1"])
  }

  @Test(
    "同じ識別子の新着が一覧に未反映なら、別の変更後も再接続か前面復帰まで消去を保留する",
    arguments: [
      PushTarget.Event.request("r-1", tab: 1), .waiting(1),
      .done(1, at: Date(timeIntervalSince1970: 5)), .done(2, at: Date(timeIntervalSince1970: 5)),
    ], [false, true])
  func defersReplacement(event: PushTarget.Event, reconnects: Bool) throws {
    let notice = target(event)
    let current = [mac()]
    var checks = foreground(current)
    let first = try checks.nextCheck()
    checks.willPresent("new", target: notice, in: current)
    let delivered = ["new": notice]
    #expect(checks.finish(first, delivered: delivered, in: current).isEmpty)
    let recheck = try checks.nextCheck()
    #expect(checks.finish(recheck, delivered: delivered, in: current).isEmpty)
    #expect(checks.begin() == nil)
    let updated = [mac(requests: ["r-2"])]
    checks.update(updated)
    let unrelated = try checks.nextCheck()
    #expect(checks.finish(unrelated, delivered: delivered, in: updated).isEmpty)
    if reconnects {
      let offline = [mac(requests: ["r-2"], link: .connecting)]
      checks.update(offline)
      let disconnected = try checks.nextCheck()
      #expect(checks.finish(disconnected, delivered: delivered, in: offline).isEmpty)
    } else {
      checks.setForeground((isActive: true, generation: 1))
    }
    checks.update(updated)
    let last = try checks.nextCheck()
    #expect(last.scope == (reconnects ? .macs([macID]) : .all))
    #expect(checks.finish(last, delivered: delivered, in: updated) == ["new"])
  }

  @Test("背面移行を観測する前に復帰しても、移行前の照合を破棄し、復帰後に全件を照合する", arguments: [false, true])
  @MainActor func invalidatesBackgroundCheck(finishesAfterReturn: Bool) async throws {
    let link = FakeLink(.sample(), tabs: [.row("done", at: 6), .row("idle", id: 2)])
    let macs = try RemoteMacs.connected(to: link)
    macs.resume()
    var checks = foreground(macs.all)
    let first = try checks.nextCheck()
    let old = PushTarget(mac: link.mac.id, event: .done(1, at: Date(timeIntervalSince1970: 5)))
    let next = PushTarget(mac: link.mac.id, event: .done(1, at: Date(timeIntervalSince1970: 6)))
    let waiting = PushTarget(mac: link.mac.id, event: .waiting(2))
    checks.willPresent("waiting", target: waiting, in: macs.all)
    link.isSilent = true
    link.replies = [.success(.init(outcome: .sent))]
    let tab = TabRef(mac: link.mac.id, id: 2)
    let sending = Task { try await macs.instruct(tab, "続けてください", attempt: UUID()) }
    await wait { link.unanswered == 1 }
    let suspension = Task.immediate { await macs.suspend() }
    #expect(link.isActive)
    #expect(macs.foregroundGeneration == 1)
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
    let delivered = ["tab": next, "waiting": waiting]
    #expect(checks.finish(resumed, delivered: delivered, in: macs.all) == ["waiting"])
    #expect(checks.begin() == nil)
    link.replace([.row("done", at: 6), .row("working", at: 7, id: 2)])
    link.isSilent = false
    _ = try await sending.value
    await suspension.value
  }

  @Test("前面で最後の Mac の登録を解除すると、その Mac の保留中の通知も消去する")
  @MainActor func removesLastMac() async throws {
    let link = FakeLink(.sample())
    let macs = try RemoteMacs.connected(to: link)
    macs.resume()
    var checks = foreground(macs.all)
    let initial = try checks.nextCheck()
    _ = checks.finish(initial, delivered: [:], in: macs.all)
    let notice = PushTarget(mac: link.mac.id, event: .waiting(1))
    checks.willPresent("waiting", target: notice, in: macs.all)
    #expect(await macs.unregister(link.mac.id) == .confirmed)
    #expect(macs.isActive)
    #expect(!macs.isInUse)
    checks.setForeground(macs.foreground)
    checks.update(macs.all)
    let check = try checks.nextCheck()
    #expect(checks.finish(check, delivered: ["waiting": notice], in: macs.all) == ["waiting"])
  }
}
