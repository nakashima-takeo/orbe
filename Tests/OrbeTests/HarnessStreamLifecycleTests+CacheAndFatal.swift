import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.fatal` 切り離し直前の確定スナップショット確保・解放と、確定／進行中キャッシュ分離を守る。
extension HarnessStreamLifecycleTests {
  /// 運転中の予期せぬ終了（`.fatal`）で切り離し直前の確定履歴（終了時同期整理の記録を含む）が
  /// `lastFatalSnapshot` に確保され、ストリーム画面で閲覧でき、再接続または閉鎖で確実に解放される。
  func testFatalCapturesShutdownSnapshotAndClearsOnReconnectOrClose() throws {
    let convId = UUID()
    let cwd = TestScratch.caseDir.path
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(conversationId: convId.uuidString, cwd: cwd))
    }

    let body = HarnessTabBody(
      conversationId: convId, cwd: cwd, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let model = HarnessStreamModel(body: body)
    var fatalBodyChangeCount = 0
    var countingFatal = false
    body.onChange = { [weak model] change in
      if countingFatal, case .bodyChanged = change { fatalBodyChangeCount += 1 }
      MainActor.assumeIsolated { model?.handleBodyChange(change) }
    }
    body.attachHub(hub)

    hub.submitHuman("!say before-crash")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    countingFatal = true
    hub.submitHuman("!crash 1 fatal-boom")
    waitForFailedBinding(body)
    countingFatal = false

    XCTAssertEqual(fatalBodyChangeCount, 1, ".fatal 遷移は .bodyChanged を 1 回に集約する")
    try assertFatalSnapshotAndStreamBanner(body: body, model: model, expectedCwd: cwd)
    let capturedSnapshot = try XCTUnwrap(body.lastFatalSnapshot)

    body.applySavedConversation(makeMinimalSavedConversation(id: convId, cwd: cwd))
    XCTAssertNil(body.lastFatalSnapshot, "applySavedConversation でスナップショットが解放される")

    // .failed → .fresh / .unavailable 遷移でもスナップショットが自動解放される。
    body.binding = .failed("retry-fresh", snapshot: capturedSnapshot)
    XCTAssertNotNil(body.lastFatalSnapshot)
    body.binding = .fresh()
    XCTAssertNil(body.lastFatalSnapshot, ".failed → .fresh 遷移でスナップショットが解放される")

    body.binding = .failed("retry-unavail", snapshot: capturedSnapshot)
    XCTAssertNotNil(body.lastFatalSnapshot)
    body.binding = .unavailable(.corruptConversation)
    XCTAssertNil(body.lastFatalSnapshot, ".failed → .unavailable 遷移でスナップショットが解放される")

    let hub2 = try Support.awaitMain {
      try await registry.waitForStoppingIfNeeded(conversationId: convId.uuidString)
      return try await registry.openNew(
        Support.makeOptions(conversationId: convId.uuidString, cwd: cwd))
    }
    body.attachHub(hub2)
    hub2.submitHuman("!crash 2 fatal-second")
    waitForFailedBinding(body)
    XCTAssertNotNil(body.lastFatalSnapshot)

    let hub3 = try Support.awaitMain {
      try await registry.waitForStoppingIfNeeded(conversationId: convId.uuidString)
      return try await registry.openNew(
        Support.makeOptions(conversationId: convId.uuidString, cwd: cwd))
    }
    body.attachHub(hub3)
    XCTAssertNil(body.lastFatalSnapshot, "attachHub による再接続成功でスナップショットが解放される")

    // 非 nil の lastFatalSnapshot を持った状態で detachForClose() を呼ぶと確実に解放される。
    body.binding = .failed("close-with-snap", snapshot: capturedSnapshot)
    XCTAssertNotNil(body.lastFatalSnapshot, "前提: 閉鎖直前に非 nil のスナップショットを保持している")
    body.detachForClose()
    XCTAssertNil(body.lastFatalSnapshot, "detachForClose で非 nil スナップショットが解放される")
    XCTAssertNil(model.liveHub, "閉鎖済みタブの liveHub は nil")
  }

  /// `HarnessBoundedCache` は上限で最古挿入キーを追い出し、`pendingChanged` の大量ストリーミングでも
  /// 確定表示列と確定 Markdown キャッシュを汚染せず、他セッション宛のイベントも表示中画面を揺らさない。
  func testBoundedCacheEvictsFIFOAndPendingStreamingDoesNotPolluteCommittedCache() throws {
    assertBoundedCacheFIFOEviction()

    let committedText = "確定済みの **Markdown** 本文です。"
    let committedDiffKey = HarnessDiffCacheKey(oldText: "old-a\n", newText: "new-a\n")
    let committedTool = HarnessEntry.tool(
      HarnessToolEntry(
        id: "t-c", title: "A.swift", kind: "edit", status: .completed,
        content: [.diff(path: "A.swift", oldText: "old-a\n", newText: "new-a\n")], output: ""))
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
        model: "gpt-5.4-codex", state: .working, isConnected: true),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: sessions,
      entriesBySession: ["s1": [.message(text: committedText), committedTool]],
      pendingBySession: ["s1": [.message(text: "streaming-0")]]
    )
    let committedBefore = model.committedProjection.items

    for step in 1...270 {
      let pendingDiffTool = HarnessPendingEntry.tool(
        HarnessToolEntry(
          id: "t-p", title: "P.swift", kind: "edit", status: .inProgress,
          content: [.diff(path: "P.swift", oldText: "p0\n", newText: "p\(step)\n")], output: ""))
      model.previewSource = HarnessStreamModel.PreviewSource(
        screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: sessions,
        entriesBySession: ["s1": [.message(text: "差し替え本文（pendingChanged では未参照）")]],
        pendingBySession: ["s1": [.message(text: "streaming-\(step)"), pendingDiffTool]],
        activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
      )
      model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    }

    assertPendingStreamingDidNotPolluteCommittedCaches(
      model: model, sessions: sessions, committedBefore: committedBefore,
      committedText: committedText, committedDiffKey: committedDiffKey)
  }

  private func assertPendingStreamingDidNotPolluteCommittedCaches(
    model: HarnessStreamModel,
    sessions: [HarnessStreamSessionSummary],
    committedBefore: [HarnessStreamItem],
    committedText: String,
    committedDiffKey: HarnessDiffCacheKey
  ) {
    XCTAssertEqual(
      model.committedProjection.items, committedBefore, "pendingChanged では確定投影を作り直さない")
    guard
      case .assistantMessage(let pendingBlocks)? = model.displayedItems.first(where: {
        $0.id == "p-message-0"
      })?.kind
    else {
      return XCTFail("進行中メッセージが表示列へ反映される")
    }
    XCTAssertEqual(pendingBlocks.first?.text.string, "streaming-270")

    var rebuiltCommittedMd = false
    _ = model.committedMarkdownCache.value(for: committedText) {
      rebuiltCommittedMd = true
      return []
    }
    XCTAssertFalse(
      rebuiltCommittedMd, "上限 256 を超えるストリーミングチャンクでも確定 Markdown キャッシュが追い出されない")

    var rebuiltCommittedDiff = false
    _ = model.committedDiffCache.value(for: committedDiffKey) {
      rebuiltCommittedDiff = true
      return .empty
    }
    XCTAssertFalse(
      rebuiltCommittedDiff, "上限 128 を超える進行中 .tool(.diff) でも確定 diff キャッシュが汚染されない")

    let displayedSnapshot = model.displayedItems
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: sessions,
      entriesBySession: ["s1": [.message(text: "ignored")], "s2": [.message(text: "child")]],
      pendingBySession: ["s1": [.message(text: "ignored")], "s2": [.message(text: "child")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
    )
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s2")))
    model.handleBodyChange(
      .hubEvent(.entriesAppended(sessionId: "s2", entries: [.message(text: "child")])))
    XCTAssertEqual(
      model.committedProjection.items, committedBefore, "他セッションの追記で確定投影を変えない")
    XCTAssertEqual(model.displayedItems, displayedSnapshot, "他セッションの進行中更新で表示列を変えない")
  }

  /// 表示中セッションの確定 diff が 128 件超、確定 Markdown が 256 件超に達しても
  /// 現セッション再利用テーブルにより O(1) ヒットを維持し FIFO キャッシュのスラッシングを起こさない。
  func testCurrentSessionReusePreventsCacheThrashingBeyondBoundedLimits() {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
        model: "gpt-5.4-codex", state: .idle, isConnected: true),
    ]
    let diffEntries: [HarnessEntry] = (0..<135).map { idx in
      .tool(
        HarnessToolEntry(
          id: "d-\(idx)", title: "f\(idx).swift", kind: "edit", status: .completed,
          content: [.diff(path: "f\(idx).swift", oldText: "o\(idx)\n", newText: "n\(idx)\n")],
          output: ""))
    }
    let mdEntries: [HarnessEntry] = (0..<265).map { idx in .message(text: "msg-\(idx)") }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: sessions,
      entriesBySession: ["s1": diffEntries + mdEntries, "s2": []]
    )
    XCTAssertEqual(model.currentSessionDiffReuse.count, 135)
    XCTAssertEqual(model.currentSessionMarkdownReuse.count, 265)

    // 境界キャッシュへカナリアを挿入し、再投影で先頭要素が境界キャッシュを追い出さないことを検証する。
    let diffCanary = HarnessDiffCacheKey(oldText: "canary-old", newText: "canary-new")
    _ = model.committedDiffCache.value(for: diffCanary) { .empty }
    _ = model.committedMarkdownCache.value(for: "canary-md") { [] }

    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))

    var diffCanaryEvicted = false
    _ = model.committedDiffCache.value(for: diffCanary) {
      diffCanaryEvicted = true
      return .empty
    }
    var mdCanaryEvicted = false
    _ = model.committedMarkdownCache.value(for: "canary-md") {
      mdCanaryEvicted = true
      return []
    }
    XCTAssertFalse(diffCanaryEvicted, "129 件超の diff 再投影でも現セッション再利用が効き FIFO スラッシングしない")
    XCTAssertFalse(mdCanaryEvicted, "257 件超の Markdown 再投影でも現セッション再利用が効き FIFO スラッシングしない")

    model.inspectSession("s2")
    XCTAssertTrue(model.currentSessionDiffReuse.isEmpty, "セッション切替で再利用テーブルを解放する")
    XCTAssertTrue(model.currentSessionMarkdownReuse.isEmpty)
  }

  /// `.live(hub)` 状態の閉鎖済みタブでは `liveHub` が即座に `nil` となり、
  /// `reloadAll()` で非ライブ化と表示列クリアが行われる（`!body.isClosed` ガード）。
  func testClosedLiveTabClearsLiveHubAndReloadAllClearsStream() throws {
    let convId = UUID()
    let cwd = TestScratch.caseDir.path
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(conversationId: convId.uuidString, cwd: cwd))
    }

    let body = HarnessTabBody(
      conversationId: convId, cwd: cwd, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let model = HarnessStreamModel(body: body)
    body.onChange = { [weak model] change in
      MainActor.assumeIsolated { model?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    hub.submitHuman("!say before-close")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertNotNil(model.liveHub, "前提: .live(hub) 状態で liveHub が非 nil")
    XCTAssertTrue(model.isLive)
    XCTAssertFalse(model.displayedItems.isEmpty)

    body.detachForClose()
    XCTAssertNil(model.liveHub, "binding が .live のままでも閉鎖済みタブの liveHub は nil")

    model.reloadAll()
    XCTAssertFalse(model.isLive, "閉鎖済みタブの reloadAll() で非ライブ化する")
    XCTAssertTrue(model.displayedItems.isEmpty, "閉鎖済みタブの reloadAll() で表示列をクリアする")
    XCTAssertNil(model.displayedSessionMeta)
    XCTAssertTrue(model.breadcrumbs.isEmpty)
  }

  /// 1 MiB 超の巨大 diff は `committedDiffCache` と `currentSessionDiffReuse` へ格納せず
  /// O(1) 短絡で `.inputTooLarge` を返し、既存の正当な diff キャッシュを追い出さない。
  func testOversizedDiffShortCircuitsWithoutPollutingCommittedDiffCache() throws {
    let smallKey = HarnessDiffCacheKey(oldText: "a\n", newText: "b\n")
    let hugeText = String(repeating: "x", count: HarnessDiffBuilder.maxInputBytes + 1)
    let smallTool = HarnessEntry.tool(
      HarnessToolEntry(
        id: "t-small", title: "small.swift", kind: "edit", status: .completed,
        content: [.diff(path: "small.swift", oldText: "a\n", newText: "b\n")], output: ""))
    let hugeTool = HarnessEntry.tool(
      HarnessToolEntry(
        id: "t-huge", title: "huge.txt", kind: "edit", status: .completed,
        content: [.diff(path: "huge.txt", oldText: nil, newText: hugeText)], output: ""))
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      entriesBySession: ["s1": [smallTool]]
    )

    // 128 枠のキャッシュを先頭カナリア＋ダミーで満たし（smallKey を追い出して canaryKey を最古へ）、
    // 1 MiB 超 diff 再投影で canaryKey が追い出されないことを確認する。
    let canaryKey = HarnessDiffCacheKey(oldText: "canary-old", newText: "canary-new")
    _ = model.committedDiffCache.value(for: canaryKey) { .empty }
    for idx in 0..<127 {
      let dummy = HarnessDiffCacheKey(oldText: "d-\(idx)", newText: "n-\(idx)")
      _ = model.committedDiffCache.value(for: dummy) { .empty }
    }

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [],
      entriesBySession: ["s1": [smallTool, hugeTool]], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
    )
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))

    guard let hugeLog = model.displayedItems.flattenedLogs.last else {
      return XCTFail("巨大 diff の作業ステップが返っていない")
    }
    XCTAssertEqual(
      hugeLog.bodyBlocks,
      [.diff(path: "huge.txt", result: .inputTooLarge, allowsEditorInspect: true)])
    XCTAssertEqual(
      Array(model.currentSessionDiffReuse.keys), [smallKey],
      "1 MiB 超 diff を currentSessionDiffReuse へ格納しない")

    var canaryEvicted = false
    _ = model.committedDiffCache.value(for: canaryKey) {
      canaryEvicted = true
      return .empty
    }
    XCTAssertFalse(canaryEvicted, "1 MiB 超 diff が committedDiffCache へ格納されず既存キーを追い出さない")
  }

  // MARK: - Helpers

  private func waitForFailedBinding(_ body: HarnessTabBody) {
    pumpMain(
      until: {
        if case .failed = body.binding { return true }
        return false
      },
      ".fatal 遷移")
  }

  private func assertFatalSnapshotAndStreamBanner(
    body: HarnessTabBody, model: HarnessStreamModel, expectedCwd: String
  ) throws {
    let snapshot = try XCTUnwrap(body.lastFatalSnapshot, ".fatal 切り離し直前のスナップショットを保持する")
    XCTAssertEqual(snapshot.cwd, expectedCwd)
    let rootSession = try XCTUnwrap(snapshot.sessions.first { $0.id == "s1" })
    XCTAssertTrue(
      rootSession.entries.contains {
        if case .message(let text) = $0 { return text.contains("before-crash") }
        return false
      },
      "クラッシュ前の確定メッセージがスナップショットに含まれる")
    XCTAssertTrue(
      rootSession.entries.contains {
        if case .cancelled(let cause, _) = $0 { return cause == .exit }
        return false
      },
      "prepareShutdown() による終了時同期整理の記録が欠落せずスナップショットに含まれる")

    guard case .stream(let banner) = model.screenMode, let banner else {
      return XCTFail("スナップショットありの .failed は上部バナー付きストリーム画面になる")
    }
    XCTAssertEqual(banner.tone, .danger)
    XCTAssertEqual(banner.primaryAction, .reconnect)
    XCTAssertFalse(model.displayedItems.isEmpty, "スナップショットから履歴が描画される")
  }

  private func assertBoundedCacheFIFOEviction() {
    var cache = HarnessBoundedCache<Int, String>(limit: 2)
    var builds = 0
    let fetch: (Int) -> String = { key in
      cache.value(for: key) {
        builds += 1
        return "v\(key)"
      }
    }
    XCTAssertEqual(fetch(1), "v1")
    XCTAssertEqual(fetch(2), "v2")
    XCTAssertEqual(fetch(1), "v1")
    XCTAssertEqual(builds, 2, "キャッシュヒット時は再生成しない")
    XCTAssertEqual(fetch(3), "v3")
    XCTAssertEqual(builds, 3)
    XCTAssertEqual(fetch(2), "v2")
    XCTAssertEqual(builds, 3, "2 番目キーは保持されている")
    XCTAssertEqual(fetch(1), "v1")
    XCTAssertEqual(builds, 4, "上限超過で最古キー 1 が追い出され再生成される")
  }
}
