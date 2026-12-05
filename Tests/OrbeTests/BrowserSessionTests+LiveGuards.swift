import Foundation
import XCTest

@testable import Orbe

/// `BrowserSession` における LIVE の非永続・`TODAY` / 閉じたタブ履歴の非汚染、
/// 稼働中閉鎖記憶の維持、通常別オリジン脱出、`deleteProfile` 時の 2 段階解放、
/// 同一 workspace 内複数 worktree の同ポート分離、および未生成停止カードの選択抑止を守る。
extension BrowserSessionTests {
  func testStoppedTransitionAndManualCloseKeepTodayAndClosedHistoryCleanAndPreserveRuntime() throws
  {
    let port = try LocalLoopbackHTTPServer.reserveClosedPort()
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    var autoOpenIds: [UUID] = []
    session.onRequestLiveAutoOpen = { autoOpenIds.append($0.id) }

    monitor.emit([try makeLiveServer(port: port)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertEqual(autoOpenIds, [entry.id])

    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let runtimeBeforeStop = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty)

    // 稼働 → 停止遷移しても TODAY タブ・閉じたタブ履歴を増やさず、閲覧中ランタイムを保持する。
    monitor.emit([])
    let stopped = try XCTUnwrap(session.liveStore.entry(id: entry.id, in: wsId))
    XCTAssertFalse(stopped.isRunning)
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty, "停止遷移で TODAY タブを残さない")
    XCTAssertTrue(session.store.closedTabs.isEmpty, "停止遷移で閉じたタブ履歴を汚さない")
    XCTAssertTrue(
      session.runtimes[entry.id] === runtimeBeforeStop, "停止しても閲覧中 LIVE ランタイムを破棄しない")

    // 再起動時は稼働表示へ復帰するのみで既存ランタイムを強制破棄しない。
    monitor.emit([try makeLiveServer(port: port)])
    XCTAssertTrue(try XCTUnwrap(session.liveStore.entry(id: entry.id, in: wsId)).isRunning)
    XCTAssertTrue(session.runtimes[entry.id] === runtimeBeforeStop)

    // TODAY 一括整理・12 時間自動整理は LIVE エントリとランタイムへ影響しない。
    _ = session.clearTodayTabs(in: localSpace.id)
    _ = session.sweepExpiredTodayTabs(now: Date().addingTimeInterval(60 * 60 * 24))
    XCTAssertEqual(session.liveStore.entries(for: wsId).count, 1)
    XCTAssertTrue(session.runtimes[entry.id] === runtimeBeforeStop)

    // 稼働中閉鎖 → 停止 → 一覧削除の順でも、閉じたタブ履歴は増えず手動閉鎖記憶は消えない。
    XCTAssertNotNil(session.closeRunningLiveEntry(entry.id))
    XCTAssertTrue(runtimeBeforeStop.isInvalidated)
    XCTAssertTrue(session.store.closedTabs.isEmpty)
    monitor.emit([])
    XCTAssertNotNil(session.removeStoppedLiveEntry(entry.id))
    XCTAssertTrue(session.store.closedTabs.isEmpty)
    XCTAssertTrue(session.liveStore.isManuallyClosed(entry.endpointKey))

    autoOpenIds.removeAll()
    monitor.emit([try makeLiveServer(port: port)])
    XCTAssertTrue(autoOpenIds.isEmpty, "稼働中閉鎖済みのポートは停止削除→再起動後も再自動オープンしない")
  }

  func testLoadNormalCrossOriginEscapesToTodayAndDeleteProfileDetachesLiveRuntime() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(3)
    let (pinnedPort, livePort, otherPort) = (ports[0], ports[1], ports[2])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let pinnedURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(pinnedPort)/pinned"))
    let pinned = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .pinned, url: pinnedURL, activate: true))

    monitor.emit([try makeLiveServer(port: livePort)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))

    // 外部転送未登録の通常別オリジン URL でも LIVE から新規 TODAY タブへ脱出し PINNED を傷つけない。
    let otherOrigin = try XCTUnwrap(URL(string: "http://127.0.0.1:\(otherPort)/guide"))
    XCTAssertTrue(session.load(otherOrigin))
    XCTAssertNil(session.activeLiveEntry)
    let escaped = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(escaped.section, .today)
    XCTAssertEqual(escaped.url, otherOrigin)
    XCTAssertNotEqual(escaped.id, pinned.id)
    XCTAssertEqual(session.store.tab(id: pinned.id)?.url, pinnedURL)
    XCTAssertNil(session.activeHandoffState)
    XCTAssertNotNil(session.runtimes[escaped.id])

    // プロファイル削除時はローカルスペースの LIVE ランタイムも 2 段階解放され、付け替え先プロファイルで再生成される。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let oldProfileId = localSpace.profileId
    let fallbackProfile = try XCTUnwrap(
      session.store.profiles.first { $0.id != oldProfileId })
    let oldRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertEqual(oldRuntime.profileId, oldProfileId)

    XCTAssertTrue(session.deleteProfile(oldProfileId, reassigningTo: fallbackProfile.id))
    XCTAssertTrue(oldRuntime.isInvalidated)
    let recreatedRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertFalse(recreatedRuntime === oldRuntime, "旧プロファイルの LIVE ランタイムを破棄して起こし直す")
    XCTAssertEqual(recreatedRuntime.profileId, fallbackProfile.id)
  }

  func testSameWorkspaceMultipleWorktreesOnSamePortDoNotShareRuntimeOrManualClose() throws {
    let sharedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let fx = makeLiveSession(roots: ["/repo/wt-a", "/repo/wt-b"])
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    var autoOpenIds: [UUID] = []
    session.onRequestLiveAutoOpen = { autoOpenIds.append($0.id) }

    let serverA = try makeLiveServer(root: "/repo/wt-a", host: "::1", port: sharedPort, pid: 101)
    let serverB = try makeLiveServer(
      root: "/repo/wt-b", host: "127.0.0.1", port: sharedPort, pid: 102)
    monitor.emit([serverA, serverB])
    let entryA = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.worktreeRoot == "/repo/wt-a" })
    let entryB = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.worktreeRoot == "/repo/wt-b" })
    XCTAssertNotEqual(entryA.id, entryB.id)

    XCTAssertNotNil(session.selectLiveEntry(entryA.id))
    let runtimeA = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertNotNil(session.selectLiveEntry(entryB.id))
    let runtimeB = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertFalse(runtimeA === runtimeB, "同ポートでも別 worktree はランタイムを共有しない")

    XCTAssertNotNil(session.closeRunningLiveEntry(entryA.id))
    XCTAssertTrue(runtimeA.isInvalidated)
    XCTAssertFalse(runtimeB.isInvalidated)
    XCTAssertTrue(session.runtimes[entryB.id] === runtimeB)
    XCTAssertTrue(session.liveStore.isManuallyClosed(entryA.endpointKey))
    XCTAssertFalse(session.liveStore.isManuallyClosed(entryB.endpointKey))

    autoOpenIds.removeAll()
    monitor.emit([])
    monitor.emit([serverA, serverB])
    XCTAssertEqual(autoOpenIds, [entryB.id], "wt-a の手動閉鎖は wt-b の自動オープンへ波及しない")
  }

  func testStoppedLiveWithoutRuntimeBlocksSelectionAndClearsOnSyncActiveDisplay() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(3)
    let (unretainedPort, retainedPort, closedPort) = (ports[0], ports[1], ports[2])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let fallbackTab = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: nil, activate: true))

    monitor.emit([
      try makeLiveServer(port: unretainedPort, pid: 201),
      try makeLiveServer(port: retainedPort, pid: 202),
    ])
    let unretained = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.port == unretainedPort })
    let retained = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.port == retainedPort })

    XCTAssertNotNil(session.selectLiveEntry(retained.id))
    let keptRuntime = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    session.liveStore.clearActiveLive(in: wsId)
    monitor.emit([])

    // ランタイム未生成の停止カードは選択できず WKWebView を作らない。
    XCTAssertNil(session.selectLiveEntry(unretained.id))
    XCTAssertNil(session.runtimes[unretained.id])
    XCTAssertNil(session.activeLiveEntry)

    // ランタイム保持中の停止カードは引き続き選択できる。
    XCTAssertEqual(session.selectLiveEntry(retained.id)?.id, retained.id)
    XCTAssertTrue(session.runtimes[retained.id] === keptRuntime)

    // 閉鎖中に選択していた未生成 LIVE が停止した場合、開放時の syncActiveDisplay で自動解除される。
    monitor.emit([try makeLiveServer(port: closedPort, pid: 203)])
    let stoppedWhileClosed = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.port == closedPort })
    XCTAssertNotNil(session.selectLiveEntry(stoppedWhileClosed.id))
    XCTAssertNil(session.runtimes[stoppedWhileClosed.id])
    monitor.emit([])
    XCTAssertEqual(session.activeLiveEntry?.id, stoppedWhileClosed.id)

    session.setBrowserOpen(true)
    XCTAssertNil(session.activeLiveEntry, "未生成のまま停止した選択中 LIVE は開放時に解除する")
    XCTAssertNil(session.runtimes[stoppedWhileClosed.id], "停止済み LIVE の WKWebView を生成しない")
    XCTAssertEqual(session.activeStandardTab?.id, fallbackTab.id)
  }
}
