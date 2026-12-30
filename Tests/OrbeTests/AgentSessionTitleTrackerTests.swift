import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentSessionTitleTrackerTests: OrbeTestCase {
  private var trackers: [AgentSessionTitleTracker] = []

  override func tearDown() {
    for tracker in trackers { tracker.stop() }
    trackers.removeAll()
    super.tearDown()
  }

  private func makeRoots() throws -> AgentSessionTitleReader.Roots {
    let base = TestScratch.caseDir.appendingPathComponent("tracker-roots", isDirectory: true)
    let claude = base.appendingPathComponent("claude", isDirectory: true)
    let codex = base.appendingPathComponent("codex.jsonl")
    let agy = base.appendingPathComponent("agy", isDirectory: true)
    try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: agy, withIntermediateDirectories: true)
    return AgentSessionTitleReader.Roots(
      claudeProjectsDir: claude, codexSessionIndexURL: codex, agyAnnotationsDir: agy)
  }

  private func makeTracker(
    roots: AgentSessionTitleReader.Roots,
    onResolve: @escaping ([AgentSessionTitleTracker.Resolution]) -> Void
  ) -> AgentSessionTitleTracker {
    let tracker = AgentSessionTitleTracker(roots: roots, onResolve: onResolve)
    trackers.append(tracker)
    return tracker
  }

  private func writeUTF8(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
  }

  private func dormantTab(command: String, sessionId: String, cwd: String = "/tmp") -> WorkspaceTab
  {
    WorkspaceTab.alone(
      restoring: TabState(
        cwd: cwd, agent: AgentSession(command: command, sessionId: sessionId), explicitTitle: nil),
      resumeSpawn: { session in ("\(session.command) --resume \(session.sessionId ?? "")", [:]) }
    )
  }

  private func liveTab(
    command: String, sessionId: String, cwd: String = "/tmp", group: TabGroup? = nil
  ) -> WorkspaceTab {
    let tab =
      if let group {
        WorkspaceTab(
          id: TestTabIds.next(), cwd: cwd, group: group, terminal: TabTerminalFake())
      } else {
        WorkspaceTab.alone(cwd: cwd)
      }
    setReportedState(tab, "working", command: command, sessionId: sessionId)
    return tab
  }

  private func bodies(_ tabs: WorkspaceTab...) -> [TerminalTabBody] {
    tabs.compactMap(\.terminalBody)
  }

  private func waitForWorkerBarrier(
    _ tracker: AgentSessionTitleTracker, via tab: WorkspaceTab, count: () -> Int
  ) {
    let before = count()
    tracker.refreshIfTracked(tab.terminalBody!)
    pumpMain(until: { count() > before }, "ioQueue の reconcile 完了バリア")
  }

  func testDormantResolvesOnceWithoutWatchingAndWatchesAfterWake() throws {
    let roots = try makeRoots()
    let dormantFile = roots.agyAnnotationsDir.appendingPathComponent("d-1.pbtxt")
    let liveFile = roots.agyAnnotationsDir.appendingPathComponent("l-1.pbtxt")
    try writeUTF8("title: \"D1\"\n", to: dormantFile)
    try writeUTF8("title: \"L1\"\n", to: liveFile)

    var received: [Int: [SessionTitleLookup]] = [:]
    let tracker = makeTracker(roots: roots) { batch in
      for item in batch { received[item.tabId, default: []].append(item.lookup) }
    }
    let dormant = dormantTab(command: "agy", sessionId: "d-1")
    let live = liveTab(command: "agy", sessionId: "l-1")
    tracker.reconcile(tabs: bodies(dormant, live))
    pumpMain(
      until: { received[dormant.id] == [.found("D1")] && received[live.id] == [.found("L1")] },
      "休眠・稼働とも初回解決が届く")

    try writeUTF8("title: \"D2\"\n", to: dormantFile)
    try writeUTF8("title: \"L2\"\n", to: liveFile)
    pumpMain(until: { received[live.id]?.last == .found("L2") }, "稼働タブの 1 回目更新（対の肯定）")
    try writeUTF8("title: \"L3\"\n", to: liveFile)
    pumpMain(until: { received[live.id]?.last == .found("L3") }, "稼働タブの 2 回目更新")
    XCTAssertEqual(received[dormant.id], [.found("D1")], "休眠タブはファイル監視で再読込されない")

    dormant.recordMaterializationStarted()
    tracker.reconcile(tabs: bodies(dormant, live))
    pumpMain(until: { received[dormant.id]?.last == .found("D2") }, "起床時の reconcile で最新化")

    try writeUTF8("title: \"D3\"\n", to: dormantFile)
    pumpMain(until: { received[dormant.id]?.last == .found("D3") }, "起床後はファイル更新へ自動追従")
  }

  func testCodexSharesWatcherAcrossLiveTabs() throws {
    let roots = try makeRoots()
    try writeUTF8(
      "{\"id\":\"c-1\",\"thread_name\":\"One\"}\n{\"id\":\"c-2\",\"thread_name\":\"Two\"}\n",
      to: roots.codexSessionIndexURL)

    var latest: [Int: SessionTitleLookup] = [:]
    let tracker = makeTracker(roots: roots) { batch in
      for item in batch { latest[item.tabId] = item.lookup }
    }
    let tab1 = liveTab(command: "codex", sessionId: "c-1")
    let tab2 = liveTab(command: "codex", sessionId: "c-2")
    tracker.reconcile(tabs: bodies(tab1, tab2))
    pumpMain(
      until: { latest[tab1.id] == .found("One") && latest[tab2.id] == .found("Two") },
      "初回解決")

    try writeUTF8(
      "{\"id\":\"c-1\",\"thread_name\":\"One v2\"}\n{\"id\":\"c-2\",\"thread_name\":\"Two v2\"}\n",
      to: roots.codexSessionIndexURL)
    pumpMain(
      until: { latest[tab1.id] == .found("One v2") && latest[tab2.id] == .found("Two v2") },
      "共有インデックス更新が両タブへ届く")
  }

  func testInitialReconcileReattachesClaudeWatcherWhenResolvedOutsideGuessedDir() throws {
    let roots = try makeRoots()
    let actual = roots.claudeProjectsDir
      .appendingPathComponent("-actual-init-dir", isDirectory: true)
      .appendingPathComponent("cl-init.jsonl")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Init\"}\n", to: actual)

    var latest: [Int: SessionTitleLookup] = [:]
    let tracker = makeTracker(roots: roots) { batch in
      for item in batch { latest[item.tabId] = item.lookup }
    }
    let tab = liveTab(command: "claude", sessionId: "cl-init", cwd: "/guessed/init")
    tracker.reconcile(tabs: bodies(tab))
    pumpMain(until: { latest[tab.id] == .found("Init") }, "推測外の実パスから初回解決")

    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Updated\"}\n", to: actual)
    pumpMain(until: { latest[tab.id] == .found("Updated") }, "張り替え済み実パスの更新を自動追従")
  }

  func testRefreshIfTrackedFiltersByTrackedLiveIdentityAndReattachesClaudeWatcher() throws {
    let roots = try makeRoots()
    let sentinelFile = roots.agyAnnotationsDir.appendingPathComponent("sent.pbtxt")
    let dormantFile = roots.agyAnnotationsDir.appendingPathComponent("dorm.pbtxt")
    let untrackedFile = roots.agyAnnotationsDir.appendingPathComponent("untr.pbtxt")
    let switchedFile = roots.agyAnnotationsDir.appendingPathComponent("sw-2.pbtxt")
    try writeUTF8("title: \"S1\"\n", to: sentinelFile)
    try writeUTF8("title: \"Dorm1\"\n", to: dormantFile)
    try writeUTF8("title: \"Untr\"\n", to: untrackedFile)
    try writeUTF8("title: \"Sw2\"\n", to: switchedFile)

    var log: [Int: [SessionTitleLookup]] = [:]
    let tracker = makeTracker(roots: roots) { batch in
      for item in batch { log[item.tabId, default: []].append(item.lookup) }
    }
    let sentinel = liveTab(command: "agy", sessionId: "sent")
    let dormant = dormantTab(command: "agy", sessionId: "dorm")
    let switched = liveTab(command: "agy", sessionId: "sw-1")
    let untracked = liveTab(command: "agy", sessionId: "untr")
    let claude = liveTab(command: "claude", sessionId: "cl-1", cwd: "/guessed/cwd")
    tracker.reconcile(tabs: bodies(sentinel, dormant, switched, claude))
    pumpMain(
      until: {
        log[sentinel.id]?.count == 1 && log[dormant.id]?.count == 1
          && log[switched.id]?.count == 1 && log[claude.id]?.count == 1
      }, "初回解決")

    try writeUTF8("title: \"Dorm2\"\n", to: dormantFile)
    setReportedState(switched, "working", command: "agy", sessionId: "sw-2")
    tracker.refreshIfTracked(untracked.terminalBody!)
    tracker.refreshIfTracked(dormant.terminalBody!)
    tracker.refreshIfTracked(switched.terminalBody!)

    try writeUTF8("title: \"S2\"\n", to: sentinelFile)
    tracker.refreshIfTracked(sentinel.terminalBody!)
    pumpMain(until: { log[sentinel.id]?.last == .found("S2") }, "追跡中タブの即時再読込（対の肯定）")
    XCTAssertNil(log[untracked.id], "未追跡タブは再読込されない")
    XCTAssertEqual(log[dormant.id], [.found("Dorm1")], "休眠タブは refreshIfTracked されない")
    XCTAssertEqual(log[switched.id], [.absent], "reconcile 前の別 sessionId 切替では二重読取しない")

    tracker.reconcile(tabs: bodies(sentinel, dormant, switched, claude))
    pumpMain(until: { log[switched.id]?.last == .found("Sw2") }, "切替後の reconcile で新セッションを即時解決")

    let actualClaude = roots.claudeProjectsDir
      .appendingPathComponent("-actual-other-dir", isDirectory: true)
      .appendingPathComponent("cl-1.jsonl")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Found\"}\n", to: actualClaude)
    tracker.refreshIfTracked(claude.terminalBody!)
    pumpMain(until: { log[claude.id]?.last == .found("Found") }, "refreshIfTracked で実パス解決")

    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Watched\"}\n", to: actualClaude)
    pumpMain(until: { log[claude.id]?.last == .found("Watched") }, "張り替えた実パスの更新を自動追従")
  }

  func testIndividualWatcherCapCoversClaudeAndAgyAndPromotesOnRemoval() throws {
    let roots = try makeRoots()
    let cap = AgentSessionTitleTracker.maxIndividualWatchers
    let claudeCount = cap / 2
    let sharedGroup = TabGroup(key: "/cap")
    var tabs: [WorkspaceTab] = []
    var files: [Int: URL] = [:]

    for i in 0...cap {
      if i < claudeCount {
        let id = "cl-\(i)"
        let url = roots.claudeProjectsDir
          .appendingPathComponent("-cap", isDirectory: true)
          .appendingPathComponent("\(id).jsonl")
        try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"init-\(i)\"}\n", to: url)
        let tab = liveTab(command: "claude", sessionId: id, cwd: "/cap", group: sharedGroup)
        tabs.append(tab)
        files[tab.id] = url
      } else {
        let id = "ag-\(i)"
        let url = roots.agyAnnotationsDir.appendingPathComponent("\(id).pbtxt")
        try writeUTF8("title: \"init-\(i)\"\n", to: url)
        let tab = liveTab(command: "agy", sessionId: id, cwd: "/cap", group: sharedGroup)
        tabs.append(tab)
        files[tab.id] = url
      }
    }

    var latest: [Int: SessionTitleLookup] = [:]
    var counts: [Int: Int] = [:]
    let tracker = makeTracker(roots: roots) { batch in
      for item in batch {
        latest[item.tabId] = item.lookup
        counts[item.tabId, default: 0] += 1
      }
    }
    tracker.reconcile(tabs: tabs.compactMap(\.terminalBody))
    pumpMain(until: { latest.count == cap + 1 }, "上限超過分を含む全タブが初回解決される")
    let watched = tabs[0]
    let overflow = tabs[cap]

    try writeUTF8("title: \"overflow-1\"\n", to: try XCTUnwrap(files[overflow.id]))
    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"w-1\"}\n", to: try XCTUnwrap(files[watched.id]))
    pumpMain(until: { latest[watched.id] == .found("w-1") }, "監視枠内タブの更新 1（対の肯定）")
    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"w-2\"}\n", to: try XCTUnwrap(files[watched.id]))
    pumpMain(until: { latest[watched.id] == .found("w-2") }, "監視枠内タブの更新 2")
    XCTAssertEqual(latest[overflow.id], .found("init-\(cap)"), "上限超過タブは監視されない")

    tracker.refreshIfTracked(overflow.terminalBody!)
    pumpMain(
      until: { latest[overflow.id] == .found("overflow-1") }, "超過タブも hook 再読込で最新化される")

    tracker.reconcile(tabs: tabs.dropFirst().compactMap(\.terminalBody))
    waitForWorkerBarrier(tracker, via: tabs[1]) { counts[tabs[1].id] ?? 0 }
    try writeUTF8("title: \"promoted\"\n", to: try XCTUnwrap(files[overflow.id]))
    pumpMain(until: { latest[overflow.id] == .found("promoted") }, "空きが出たら監視へ繰り上がる")
  }
}
