import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

struct PushTargetTests {
  let macID = UUID()

  func target(_ event: PushTarget.Event) -> PushTarget { PushTarget(mac: macID, event: event) }

  func mac(
    _ state: Mac.AgentState? = nil, requests: [Mac.Request.ID] = [], link: Mac.Link = .connected
  ) -> Mac {
    let workspace = UUID()
    let tab = Mac.Tab(
      id: 1, workspaceID: workspace, title: "タブ 1",
      activity: state.map { Mac.Activity(state: $0, changedAt: Date(timeIntervalSince1970: 0)) })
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

  @Test("問い合わせは、タブの状態に関わらず、一覧に残っている間は続いている。待ちと完了は、タブがその状態の間だけ続いている")
  func endsWithSubject() {
    let request = target(.request("r-1", tab: 1))
    #expect(!request.isOver(in: [mac(.working, requests: ["r-1"])]))
    #expect(request.isOver(in: [mac(.waiting, requests: ["r-2"])]))
    #expect(!target(.waiting(1)).isOver(in: [mac(.waiting)]))
    #expect(target(.waiting(1)).isOver(in: [mac(.working)]))
    #expect(!target(.done(1)).isOver(in: [mac(.done(message: nil))]))
    #expect(target(.done(1)).isOver(in: [mac(.idle)]))
    #expect(target(.done(2)).isOver(in: [mac(.done(message: nil))]))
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
