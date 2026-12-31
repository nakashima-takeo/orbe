import Foundation
import OrbeSessionLog
import XCTest

@testable import Orbe

final class ClosedAgentsSnapshotTests: OrbeTestCase {
  private let base = Date(timeIntervalSince1970: 1_800_000_000)

  private func event(
    _ id: String, at seconds: TimeInterval, closed: SessionEvent.CloseOrigin? = nil,
    rootPath: String = "/repo", cwd: String? = nil, title: String? = nil
  ) -> SessionEvent {
    guard let agent = SessionEvent.Agent(command: "claude", sessionId: id) else {
      preconditionFailure("unsafe fixture sessionId: \(id)")
    }
    return SessionEvent(
      ts: base.addingTimeInterval(seconds),
      kind: closed.map { .closed(origin: $0, reason: nil, title: title) } ?? .opened,
      workspace: .init(name: "ws", rootPath: rootPath), cwd: cwd ?? rootPath + "/src/\(id)",
      agent: agent)
  }

  func testItemsAreFilteredByRootPathExcludePresentAndRunNewestFirst() {
    let events = [
      event("a", at: 0), event("b", at: 0), event("other", at: 0, rootPath: "/elsewhere"),
      event("a", at: 10, closed: .process, title: "deploy-api"),
      event("b", at: 12, closed: .process, cwd: "/repo/"),
      event("other", at: 13, closed: .process, rootPath: "/elsewhere"),
      event("c", at: 0), event("c", at: 100, closed: .gesture, title: "release notes"),
      event("live", at: 0),
    ]
    func items(present: Set<String> = [], rootPath: String) -> [ClosedAgentItem] {
      ClosedAgentsSnapshot(events: events, present: present, rootPath: rootPath)
        .items(record: { _ in .unavailable }, sentMessages: { _ in .unavailable })
    }
    let closed = items(rootPath: "/repo")

    XCTAssertEqual(
      closed.map(\.anchorKey), ["terminal:c", "terminal:b", "terminal:a"],
      "平らに新しい順・他 WS は落ちる・生きているものは出ない")
    XCTAssertEqual(
      closed.map(\.heading), ["release notes", "Terminal", "deploy-api"],
      "記録を読めなければ、閉じた時点のタイトルを見出しにする")
    XCTAssertEqual(
      closed.map(\.folderName), ["c", nil, "a"], "フォルダーは、cwd が workspace のルートと違う会話だけに出す")
    XCTAssertEqual(
      items(present: ["b"], rootPath: "/repo").map(\.anchorKey), ["terminal:c", "terminal:a"],
      "present は除く")
    XCTAssertTrue(items(rootPath: "/nowhere").isEmpty, "一致する workspace が無ければ空")
  }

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
    let items = ClosedAgentsSnapshot(
      events: events, present: [], closedConversations: summaries,
      openConversationIds: [alreadyOpen], workspaceId: wsId, rootPath: "/repo"
    ).items(record: { _ in .unavailable }, sentMessages: { _ in .unavailable })

    XCTAssertEqual(
      items.map(\.anchorKey),
      ["harness:\(idMatch.uuidString)", "terminal:term-1", "harness:\(rootMatch.uuidString)"],
      "closedAt 降順で統合し、開中・別 WS・未閉鎖を除外する")
    XCTAssertEqual(items.map(\.heading), ["移動後会話", "端末作業", "閉鎖名"])
    XCTAssertEqual(items.map(\.cliName), ["codex", "claude", "claude"])
  }
}
