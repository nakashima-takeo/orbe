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

    body.applySavedConversation(makeMinimalSavedConversation(id: convId, cwd: cwd))
    XCTAssertNil(body.lastFatalSnapshot, "applySavedConversation でスナップショットが解放される")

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
  }

  /// `HarnessBoundedCache` は上限で最古挿入キーを追い出し、`pendingChanged` の大量ストリーミングでも
  /// 確定表示列と確定 Markdown キャッシュを汚染せず、他セッション宛のイベントも表示中画面を揺らさない。
  func testBoundedCacheEvictsFIFOAndPendingStreamingDoesNotPolluteCommittedCache() throws {
    assertBoundedCacheFIFOEviction()

    let committedText = "確定済みの **Markdown** 本文です。"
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
      entriesBySession: ["s1": [.message(text: committedText)]],
      pendingBySession: ["s1": [.message(text: "streaming-0")]]
    )
    let committedBefore = model.displayedCommittedItems

    for step in 1...270 {
      model.previewSource = HarnessStreamModel.PreviewSource(
        screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: sessions,
        entriesBySession: ["s1": [.message(text: "差し替え本文（pendingChanged では未参照）")]],
        pendingBySession: ["s1": [.message(text: "streaming-\(step)")]],
        activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
      )
      model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    }

    XCTAssertEqual(model.displayedCommittedItems, committedBefore, "pendingChanged では確定列を再投影しない")
    guard case .assistantMessage(let pendingBlocks)? = model.displayedPendingItems.first?.kind
    else {
      return XCTFail("進行中メッセージが表示列へ反映される")
    }
    XCTAssertEqual(pendingBlocks.first?.text.string, "streaming-270")

    var rebuiltCommitted = false
    _ = model.committedMarkdownCache.value(for: committedText) {
      rebuiltCommitted = true
      return []
    }
    XCTAssertFalse(
      rebuiltCommitted, "上限 256 を超えるストリーミングチャンクでも確定 Markdown キャッシュが追い出されない")

    let pendingSnapshot = model.displayedPendingItems
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: sessions,
      entriesBySession: ["s1": [.message(text: "ignored")], "s2": [.message(text: "child")]],
      pendingBySession: ["s1": [.message(text: "ignored")], "s2": [.message(text: "child")]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:]
    )
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s2")))
    model.handleBodyChange(
      .hubEvent(.entriesAppended(sessionId: "s2", entries: [.message(text: "child")])))
    XCTAssertEqual(model.displayedCommittedItems, committedBefore, "他セッションの追記で確定列を変えない")
    XCTAssertEqual(model.displayedPendingItems, pendingSnapshot, "他セッションの進行中更新で進行中列を変えない")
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
    XCTAssertFalse(model.displayedCommittedItems.isEmpty, "スナップショットから履歴が描画される")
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
