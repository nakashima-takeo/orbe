import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension PushTargetTests {
  @Test("通知を問い合わせ・タブの待ちと完了・ジョブの確認待ち・不明な種類に分類する") func readsSubject() throws {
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
        #expect(fallback.status(in: [mac(state, at: 5)]) == .unmatched)
      }
    }
  }
}
