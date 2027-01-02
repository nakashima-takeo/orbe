import Foundation
import OrbeRemoteWire
import Testing
import UserNotifications

@testable import OrbeMobile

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
    var nextFailure = RemoteState.Tab.connectFailure(at: 6)
    nextFailure.startId = startID
    link.replace([nextFailure], starts: [startRow])
    #expect(state.presentationOptions(for: laterFailure) == banner)
    #expect(state.presentationOptions(for: done) == banner)

    var cleared = RemoteState.Tab.row(nil, kind: "harness")
    cleared.startId = startID
    link.replace([cleared], starts: [startRow])
    state.path = []
    state.open(.detail(.start(startRef)))
    state.show()
    link.replace([failure], starts: [startRow])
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

  @Test("古い完了を表示中または再読完了前に新しい完了通知が届いた場合はバナーを表示し、再読完了後は省く", arguments: [false, true])
  func showsBannerUntilLatestCompletionIsLoaded(showsScreen: Bool) async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let next = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))
    if showsScreen {
      link.conversations = [.success(.init(prompt: nil, response: nil))]
    }
    let agent = showsScreen ? "agy" : "claude"
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("done", at: 5, agent: agent)], requests: [])
    state.open(.detail(.tab(tab)))
    try await read()
    if showsScreen { try await read() }
    #expect(state.presentationOptions(for: done) == [.list, .sound])

    link.replace([.row("done", at: 6, agent: agent)])
    #expect(state.presentationOptions(for: next) == banner)
    #expect(state.presentationOptions(for: done) == banner)

    state.show()
    #expect(state.presentationOptions(for: next) == banner)
    #expect(state.presentationOptions(for: done) == banner)

    if showsScreen {
      await macs.read(.conversation(tab))
      state.show()
      #expect(state.presentationOptions(for: next) == banner)
      #expect(state.presentationOptions(for: done) == banner)
      await macs.read(.screen(tab))
      state.show()
    } else {
      try await read()
    }
    #expect(state.presentationOptions(for: next) == [.list, .sound])
    #expect(state.presentationOptions(for: done) == [.list, .sound])
  }

  @Test("ハーネス開始の失敗画面を表示中は同一試行の完了バナーを省き、別試行では表示する")
  func hidesBannerWhileShowingFailedHarnessStart() async throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    var failure = RemoteState.Tab.connectFailure(at: 5)
    failure.startId = startID
    let at = try #require(failure.stateChangedAt)
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: failure.workspaceId, agent: "harness", state: "failed",
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "アダプタが見つかりません。", stateChangedAt: at)
    let sameFailure = PushTarget(
      mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 5)))
    let laterFailure = PushTarget(
      mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))

    link.state = RemoteState(
      workspaces: [.sample], tabs: [failure], requests: [], starts: [startRow])
    state.open(.detail(.start(startRef)))
    state.show()
    #expect(state.presentationOptions(for: sameFailure) == [.list, .sound])
    #expect(state.presentationOptions(for: done) == [.list, .sound])
    #expect(state.presentationOptions(for: laterFailure) == banner)

    var retry = RemoteState.Tab.connectFailure(at: 6)
    retry.startId = startID
    link.replace([retry], starts: [startRow])
    #expect(state.presentationOptions(for: laterFailure) == banner)
    #expect(state.presentationOptions(for: done) == banner)
    state.show()
    #expect(state.presentationOptions(for: laterFailure) == banner)
    #expect(state.presentationOptions(for: done) == banner)
  }

  @Test(
    "既読後に状態が消えたハーネス初回接続失敗は、failed・not_started 開始行の時刻以前を前面非表示にし、新しい時刻と時刻欠落は表示する",
    arguments: ["failed", "not_started"])
  func suppressesClearedHarnessFailureNotificationUsingStartTimestamp(startState: String) throws {
    let banner: UNNotificationPresentationOptions = [.banner, .list, .sound]
    let startID = UUID()
    let startRef = StartRef(mac: tab.mac, id: startID)
    let at = RemoteTimestamp(Date(timeIntervalSince1970: 5))
    var cleared = RemoteState.Tab.row(nil, kind: "harness")
    cleared.startId = startID
    let startRow = RemoteState.Start(
      startId: startID, workspaceId: cleared.workspaceId, agent: "harness", state: startState,
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      message: "失敗しました", stateChangedAt: at)

    link.state = RemoteState(
      workspaces: [.sample], tabs: [cleared], requests: [], starts: [startRow])
    let earlier = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 4)))
    let same = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 5)))
    let later = PushTarget(mac: tab.mac, event: .done(tab.id, at: Date(timeIntervalSince1970: 6)))

    #expect(state.presentationOptions(for: earlier) == [])
    #expect(state.presentationOptions(for: same) == [])
    #expect(state.presentationOptions(for: later) == banner)
    #expect(state.presentationOptions(for: done) == banner)

    state.open(.detail(.start(startRef)))
    state.show()
    #expect(state.presentationOptions(for: same) == [])
    #expect(state.presentationOptions(for: later) == banner)
  }
}
