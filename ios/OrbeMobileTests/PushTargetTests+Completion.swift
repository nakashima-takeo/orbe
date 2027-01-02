import Foundation
import Testing

@testable import OrbeMobile

extension PushTargetTests {
  private func clearedHarnessMac(
    startState: Mac.Start.State, at seconds: TimeInterval? = 5
  ) -> Mac {
    let startID = UUID()
    let tab = Mac.Tab(
      id: 1, workspaceID: workspace, title: "タブ 1", kind: .harness, agent: "claude",
      activity: nil, acceptsInstruction: false, startID: startID)
    let start = Mac.Start(
      id: startID, workspaceID: workspace, agent: "harness", state: startState,
      excerpt: "直して", message: "失敗しました",
      stateChangedAt: seconds.map { Date(timeIntervalSince1970: $0) })
    return Mac(
      id: macID, name: "MacBook Pro", link: .connected,
      contents: Mac.Contents(tabs: [tab], starts: [start]))
  }

  @Test(
    "既読後に状態が消えたハーネスタブは、failed・not_started 開始行の時刻以前を既読・終了確定とし、新しい時刻は保留外で消去する",
    arguments: [Mac.Start.State.failed, .notStarted])
  func resolvesClearedHarnessFailureUsingStartTimestamp(startState: Mac.Start.State) throws {
    let cleared = [clearedHarnessMac(startState: startState, at: 5)]
    let earlier = target(.done(1, at: Date(timeIntervalSince1970: 4)))
    let same = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let later = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let untimed = target(.done(1))

    #expect(earlier.status(in: cleared) == .superseded)
    #expect(earlier.isOver(in: cleared))
    #expect(!earlier.awaitsUpdate(in: cleared))
    #expect(same.status(in: cleared) == .read)
    #expect(same.isOver(in: cleared))
    #expect(!same.awaitsUpdate(in: cleared))
    #expect(later.status(in: cleared) == .unmatched)
    #expect(later.isOver(in: cleared))
    #expect(later.awaitsUpdate(in: cleared))
    #expect(untimed.status(in: cleared) == .unmatched)
    #expect(untimed.isOver(in: cleared))
    #expect(!untimed.awaitsUpdate(in: cleared))

    var checks = foreground(cleared)
    checks.willPresent("earlier", target: earlier, in: cleared)
    checks.willPresent("same", target: same, in: cleared)
    checks.willPresent("later", target: later, in: cleared)
    let delivered = ["earlier": earlier, "same": same, "later": later]
    #expect(try checks.reconcile(delivered, in: cleared).sorted() == ["earlier", "same"])

    var unheld = foreground(cleared)
    #expect(try unheld.reconcile(["later": later], in: cleared) == ["later"])

    var retried = cleared
    retried[0].contents?.tabs[0].activity = Mac.Activity(
      state: .done(message: nil), changedAt: Date(timeIntervalSince1970: 6))
    #expect(try checks.reconcile(["later": later], in: retried).isEmpty)
    #expect(try checks.reconcile(["later": later], in: cleared) == ["later"])

    let working = [mac(.working, at: 4)]
    var deferred = foreground(working)
    deferred.willPresent("same", target: same, in: working)
    #expect(try deferred.reconcile(["same": same], in: working).isEmpty)
    #expect(try deferred.reconcile(["same": same], in: cleared) == ["same"])
  }

  @Test("不明な開始行や時刻のない開始行では状態消去タブを既読確定とせず保留する")
  func keepsUnmatchedWhenClearedStartCannotConfirm() {
    let same = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    for candidate in [
      clearedHarnessMac(startState: .unknown, at: 5),
      clearedHarnessMac(startState: .failed, at: nil),
      clearedHarnessMac(startState: .notStarted, at: nil),
    ] {
      #expect(same.status(in: [candidate]) == .unmatched)
      #expect(same.awaitsUpdate(in: [candidate]))
    }
  }

  @Test("未登録の Mac と終了確定した問い合わせは ended、一覧不一致は unmatched に分ける")
  func separatesEndedFromUnmatched() {
    let request = target(.request("r-1", tab: 1))
    #expect(request.status(in: []) == .ended)
    var endedMac = mac(.waiting, requests: ["r-1"])
    endedMac.endedRequests = ["r-1"]
    #expect(request.status(in: [endedMac]) == .ended)
    #expect(!request.awaitsUpdate(in: [endedMac]))
    #expect(request.status(in: [mac(.waiting, requests: ["r-2"])]) == .unmatched)
    #expect(request.awaitsUpdate(in: [mac(.waiting, requests: ["r-2"])]))
    #expect(target(.waiting(1)).status(in: [mac(.working)]) == .unmatched)
  }
}
