import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct PushOpeningTests {
  enum Interruption: CaseIterable {
    case openingScreen, switchingList, leavingApp
  }

  let link: FakeLink
  let state: AppState
  let tab: Subject
  let request: Subject

  init() throws {
    link = FakeLink(.sample(), tabs: [.row("waiting")], requests: [.permission("r-1")])
    state = AppState(macs: try RemoteMacs.connected(to: link))
    tab = .tab(TabRef(mac: link.mac.id, id: 1))
    request = .request(RequestRef(mac: link.mac.id, id: "r-1"))
  }

  func open(_ event: PushTarget.Event) {
    state.open(PushTarget(mac: link.mac.id, event: event))
  }

  func replaceRequests(_ requests: [RemoteRequest]) {
    link.state = RemoteState(workspaces: [.sample], tabs: [.row("waiting")], requests: requests)
  }

  @Test("問い合わせの通知を押すと、開いていた画面を閉じて一覧で接続を待ち、つながった時点の一覧で、その問い合わせを開く")
  func waitsForConnection() async {
    link.status = .connecting
    replaceRequests([])
    state.show(.workspaces)
    state.path = [.settings(), .addMac]
    open(.request("r-1", tab: 1))
    await Task.yield()
    #expect(state.root == .agents)
    #expect(state.path.isEmpty)
    replaceRequests([.permission("r-1")])
    link.status = .connected
    await state.opening?.value
    #expect(state.path == [.detail(request)])
    #expect(state.notice == nil)
  }

  @Test("終了した問い合わせの通知を押すと、終了したことを知らせて会話を開き、タブが無ければ一覧に戻る")
  func opensTabOfEndedRequest() {
    replaceRequests([.permission("r-2")])
    let notice = Notice(text: "この問い合わせは終了しています")
    open(.request("r-1", tab: 1))
    #expect(state.path == [.detail(tab)])
    #expect(state.notice == notice)
    state.dismissNotice()
    open(.request("r-1", tab: 1))
    #expect(state.path == [.detail(tab)])
    #expect(state.notice == notice)
    open(.request("r-1", tab: nil))
    #expect(state.path.isEmpty)
    #expect(state.notice == notice)
  }

  @Test("待ちと完了の通知はタブを開き、アプリから開けないジョブの確認待ちは、一覧で Mac での確認を求める")
  func opensOtherKinds() {
    for event in [.waiting(1), .done(1), .other(tab: 1)] as [PushTarget.Event] {
      state.path = []
      open(event)
      #expect(state.path == [.detail(tab)])
      #expect(state.notice == nil)
    }
    open(.other(tab: nil))
    #expect(state.path.isEmpty)
    #expect(state.notice == nil)
    for (name, text) in [
      ("夜間テスト", "「夜間テスト」: MacBook Pro で確認してください。"), (nil, "MacBook Pro で確認してください。"),
    ] {
      state.path = [.detail(tab)]
      open(.jobWaiting(name: name))
      #expect(state.path.isEmpty)
      #expect(state.notice == Notice(text: text, kind: .warning))
    }
  }

  @Test("接続できない Mac と登録の無い Mac の通知を押すと一覧のままにし、後からつながっても開かない")
  func staysOnListWithoutConnection() async {
    link.status = .connecting
    open(.request("r-1", tab: 1))
    await Task.yield()
    link.status = .unreachable(.noTailnet)
    await state.opening?.value
    link.status = .connected
    #expect(state.path.isEmpty)
    state.path = [.settings()]
    state.open(PushTarget(mac: UUID(), event: .done(1)))
    #expect(state.path.isEmpty)
  }

  @Test("接続を待つ間に別の画面を開くか、アプリを離れると、つながっても開かない", arguments: Interruption.allCases)
  func givesUpWhenInterrupted(by interruption: Interruption) async {
    link.status = .connecting
    state.resume()
    open(.request("r-1", tab: 1))
    await Task.yield()
    switch interruption {
    case .openingScreen: state.open(.settings())
    case .switchingList: state.show(.workspaces)
    case .leavingApp: await state.suspend()
    }
    link.status = .connected
    await state.opening?.value
    #expect(state.path == (interruption == .openingScreen ? [.settings()] : []))
  }

  @Test(
    "アプリが前面に出る前に押した通知は、その後に「背面」と伝わっても、つながったときに開く", arguments: [false, true])
  func opensWhenLaunched(isReturning: Bool) async {
    link.status = .connecting
    if isReturning {
      state.resume()
      await state.suspend()
    }
    open(.request("r-1", tab: 1))
    await Task.yield()
    await state.suspend()
    state.resume()
    link.status = .connected
    await state.opening?.value
    #expect(state.path == [.detail(request)])
  }

  @Test("同じ画面をすでに開いていれば、接続を待たずに、そのまま残す") func keepsOpenScreen() {
    link.status = .connecting
    for (subject, event) in [(request, .request("r-1", tab: 1)), (tab, .done(1))]
      as [(Subject, PushTarget.Event)]
    {
      state.path = [.detail(subject)]
      open(event)
      #expect(state.path == [.detail(subject)])
    }
  }

  @Test("ハーネス初回接続失敗の failed 行を持つタブの完了通知は失敗画面を開き、別試行ではタブを開く")
  func opensFailedStartForMatchingHarnessConnectFailure() throws {
    let startID = UUID()
    let startRef = StartRef(mac: link.mac.id, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "failed",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "アダプタが見つかりません。", stateChangedAt: at)

    link.replace([failure], starts: [startRow])
    for event in [.done(1, at: Date(timeIntervalSince1970: 5)), .done(1)] as [PushTarget.Event] {
      state.path = []
      open(event)
      #expect(state.path == [.detail(.start(startRef))])
    }

    link.status = .connecting
    open(.done(1, at: Date(timeIntervalSince1970: 5)))
    #expect(state.path == [.detail(.start(startRef))])

    link.status = .connected
    var retry = RemoteState.Tab.connectFailure(at: 6)
    retry.startId = startID
    link.replace([retry], starts: [startRow])
    state.path = []
    open(.done(1, at: Date(timeIntervalSince1970: 6)))
    #expect(state.path == [.detail(tab)])
  }

  @Test("既読後の未接続ハーネスタブに時刻付き failed 行が残る完了通知は失敗画面を開き、時刻欠落や稼働中タブではタブを開く")
  func opensFailedStartForClearedHarnessTabAndRejectsUntimedOrActiveTab() throws {
    let startID = UUID()
    let startRef = StartRef(mac: link.mac.id, id: startID)
    let at = RemoteTimestamp(Date(timeIntervalSince1970: 5))
    let failedRow = RemoteState.Start(
      startId: startID, workspaceId: RemoteState.Workspace.sample.id, agent: "harness",
      state: "failed", startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)),
      promptExcerpt: "直して", message: "アダプタが見つかりません。", stateChangedAt: at)
    let untimedRow = RemoteState.Start(
      startId: startID, workspaceId: RemoteState.Workspace.sample.id, agent: "harness",
      state: "failed", startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)),
      promptExcerpt: "直して", message: "取り消しました。")
    func linked(_ base: RemoteState.Tab) -> RemoteState.Tab {
      var copy = base
      copy.startId = startID
      return copy
    }

    let cleared = linked(.row(nil, kind: "harness"))
    link.replace([cleared], starts: [failedRow])
    for event in [.done(1), .done(1, at: at.date)] as [PushTarget.Event] {
      state.path = []
      open(event)
      #expect(state.path == [.detail(.start(startRef))])
    }

    link.status = .connecting
    open(.done(1))
    #expect(state.path == [.detail(.start(startRef))])
    link.status = .connected

    for row in [linked(.connectFailure(at: 5)), cleared] {
      link.replace([row], starts: [untimedRow])
      state.path = []
      open(.done(1))
      #expect(state.path == [.detail(tab)])
    }

    for row in [
      linked(.row("working", at: 6, kind: "harness", acceptsInstruction: false)),
      linked(.row(nil, kind: "harness", acceptsInstruction: true)),
      linked(.row(nil, kind: "harness", isDormant: true, acceptsInstruction: false)),
      linked(.row(nil, kind: "harness", heldByJob: true, acceptsInstruction: false)),
      linked(.row(nil, kind: "terminal", acceptsInstruction: false)),
    ] {
      link.replace([row], starts: [failedRow])
      state.path = []
      open(.done(1))
      #expect(state.path == [.detail(tab)])
    }
  }
}
