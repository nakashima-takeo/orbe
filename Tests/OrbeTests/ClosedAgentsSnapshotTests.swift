import Foundation
import OrbeSessionLog
import XCTest

@testable import Orbe

/// ⇧⌘T 一覧の導出（pure）。壊れると別 workspace で閉じたものが混ざるか、並びが古い順になる。
final class ClosedAgentsSnapshotTests: OrbeTestCase {
  private let base = Date(timeIntervalSince1970: 1_800_000_000)

  private func event(
    _ id: String, at seconds: TimeInterval, closed: SessionEvent.CloseOrigin? = nil,
    rootPath: String = "/repo", title: String? = nil
  ) -> SessionEvent {
    SessionEvent(
      ts: base.addingTimeInterval(seconds),
      kind: closed.map { .closed(origin: $0, reason: nil, title: title) } ?? .opened,
      workspace: .init(name: "ws", rootPath: rootPath), cwd: rootPath + "/src/\(id)",
      agent: .init(command: "claude", sessionId: id))
  }

  func testItemsAreFilteredByRootPathExcludePresentAndRunNewestFirst() {
    let events = [
      event("a", at: 0), event("b", at: 0), event("other", at: 0, rootPath: "/elsewhere"),
      event("a", at: 10, closed: .process, title: "deploy-api"),
      event("b", at: 12, closed: .process),
      event("other", at: 13, closed: .process, rootPath: "/elsewhere"),
      event("c", at: 0), event("c", at: 100, closed: .gesture, title: "release notes"),
      event("live", at: 0),
    ]
    let items = ClosedAgentsSnapshot.items(events: events, present: [], rootPath: "/repo")

    XCTAssertEqual(
      items.map(\.anchorKey), ["terminal:c", "terminal:b", "terminal:a"],
      "平らに新しい順・他 WS は落ちる・生きているものは出ない")
    XCTAssertEqual(items.map(\.origin), [.gesture, .process, .process])
    XCTAssertEqual(
      items.map(\.title), ["release notes", nil, "deploy-api"], "closed の title をそのまま持つ")
    XCTAssertEqual(
      ClosedAgentsSnapshot.items(events: events, present: ["b"], rootPath: "/repo").map(
        \.anchorKey),
      ["terminal:c", "terminal:a"], "present は除く")
    XCTAssertTrue(
      ClosedAgentsSnapshot.items(events: events, present: [], rootPath: "/nowhere").isEmpty,
      "一致する workspace が無ければ空")
  }

  /// 端末ログとハーネス会話 DB の閉鎖済み会話を `closedAt` 降順で統合し、
  /// `workspaceId` または `workspaceRootPath` 一致で抽出し、`openConversationIds` を除外し、
  /// `closure.title ?? summary.title` と日英 `agentLabel` を返す。
  func testMergesTerminalAndHarnessClosedConversationsWithWorkspaceMatchAndExclusions() {
    let wsId = UUID()
    let idMatch = UUID()
    let rootMatch = UUID()
    let alreadyOpen = UUID()
    let otherWS = UUID()
    let unclosed = UUID()

    let events = [
      event("term-1", at: 0),
      event("term-1", at: 20, closed: .gesture, title: "端末作業"),
    ]
    func summary(
      _ id: UUID, ws: UUID, root: String, title: String, kind: HarnessAgentKind = .codex,
      closedAt: TimeInterval?, closureTitle: String? = nil
    ) -> HarnessConversationSummary {
      HarnessConversationSummary(
        id: id.uuidString, cwd: root + "/sub", workspaceId: ws, workspaceRootPath: root,
        title: title, rootKind: kind, rootModel: nil, createdAt: base, updatedAt: base,
        closure: closedAt.map {
          HarnessConversationClosure(
            closedAt: base.addingTimeInterval($0), origin: .gesture, title: closureTitle)
        })
    }

    let summaries = [
      summary(idMatch, ws: wsId, root: "/moved", title: "移動後会話", closedAt: 30),
      summary(
        rootMatch, ws: UUID(), root: "/repo", title: "元名", kind: .claude, closedAt: 10,
        closureTitle: "閉鎖名"),
      summary(alreadyOpen, ws: wsId, root: "/repo", title: "開中", closedAt: 40),
      summary(otherWS, ws: UUID(), root: "/other", title: "別WS", closedAt: 50),
      summary(unclosed, ws: wsId, root: "/repo", title: "未閉鎖", closedAt: nil),
    ]
    let items = ClosedAgentsSnapshot.items(
      events: events, present: [], closedConversations: summaries,
      openConversationIds: [alreadyOpen.uuidString], workspaceId: wsId, rootPath: "/repo")

    XCTAssertEqual(
      items.map(\.anchorKey),
      ["harness:\(idMatch.uuidString)", "terminal:term-1", "harness:\(rootMatch.uuidString)"],
      "closedAt 降順で統合し、開中・別 WS・未閉鎖を除外する")
    XCTAssertEqual(items.map(\.title), ["移動後会話", "端末作業", "閉鎖名"])
    XCTAssertEqual(
      items[0].agentLabel(l10n: LocalizationStore(language: .ja)), "ハーネス · codex")
    XCTAssertEqual(
      items[0].agentLabel(l10n: LocalizationStore(language: .en)), "Harness · codex")
  }
}
