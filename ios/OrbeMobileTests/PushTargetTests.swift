import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

struct PushTargetTests {
  let macID = UUID()

  func target(_ event: PushTarget.Event) -> PushTarget { PushTarget(mac: macID, event: event) }

  func mac(
    _ state: Mac.AgentState? = nil, at seconds: TimeInterval = 0,
    requests: [Mac.Request.ID] = [], link: Mac.Link = .connected
  ) -> Mac {
    let workspace = UUID()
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
    "完了通知が一覧に先着したら消去を保留し、一覧の更新後は時刻が同じか不明な場合だけ状態で判定する",
    arguments: [
      (.working, .ended), (.waiting, .ended), (.idle, .ended), (.done(message: "回答"), .ongoing),
    ] as [(Mac.AgentState, PushTarget.Status)])
  func matchesCompletionTime(state: Mac.AgentState, atSameTime: PushTarget.Status) {
    let notice = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    #expect(notice.status(in: [mac(state, at: 4)]) == .ongoing)
    #expect(notice.status(in: [mac(state, at: 5)]) == atSameTime)
    let later = mac(state, at: 6)
    #expect(notice.status(in: [later]) == .superseded)
    #expect(notice.isOver(in: [later]))
    #expect(target(.done(1)).status(in: [later]) == atSameTime)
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
      #expect(fallback.status(in: [mac(.working)]) == .ended)
    }
  }

  @Test("照合中に前面表示した識別子だけを消去から除外し、置き換わった通知を再照合する")
  func rechecksReplacedNotification() {
    let first = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let next = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let current = mac(.done(message: "回答"), at: 6)
    var check = PushReconciliation()
    check.begin()
    let delivered = ["tab-1": first, "tab-2": target(.done(2))]
    check.willPresent("tab-1")
    let result = check.finish(delivered, in: [current])
    #expect(result.remove == ["tab-2"])
    #expect(result.recheck)
    check.begin()
    let updated = check.finish(["tab-1": next], in: [current])
    #expect(updated.remove.isEmpty)
    #expect(!updated.recheck)
    check.begin()
    let read = check.finish(["tab-1": next], in: [mac(.idle, at: 6)])
    #expect(read.remove == ["tab-1"])
    #expect(!read.recheck)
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
