import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフで新親へ渡す引き継ぎ文脈（`HarnessHandoffContext`）の決定論的な抽出と上限を守る。
/// 保存済み会話を `HarnessHub.makeResumed` で復元した本物のセッション木から抽出する（プロセスは起動しない）。
///
/// 壊れると何が起きるか: 新親が直近の変更ファイル・続行できる子・対話の流れを取り違える、上限を超えた巨大な
/// システムプロンプトで新 CLI の起動に失敗する、履歴内の文字列で境界タグを偽装される。
@MainActor
final class HarnessHandoffContextTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport
  typealias Fixture = HarnessHandoffContextFixture

  /// 変更ファイルは親の正本上の活動位置（子の差分は子の最終活動位置）で新しい順に並び、同一パスの差分行数は合算する。
  /// 作業ディレクトリ配下は相対パスにし、失敗したツールの差分は数えない。
  func testChangedFilesFollowRootAnchorsMergeLineCountsAndNormalizeCwd() throws {
    let cwd = TestScratch.caseDir.path
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "変更して"),
      Fixture.tool("t1", diffs: [Fixture.diff("\(cwd)/a.swift", "x\n", "x\ny\n")]),
      Fixture.tool("t2", diffs: [Fixture.diff("\(cwd)/a.swift", "x\ny\n", "z\ny\n")]),
      Fixture.tool("t3", status: .failed, diffs: [Fixture.diff("\(cwd)/failed.swift", nil, "f\n")]),
      Fixture.agentStarted("s2"),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      Fixture.delivered(.childDone, "s2 の完了報告", summary: "s2 完了"),
      Fixture.tool("t4", diffs: [Fixture.diff("\(cwd)/c.swift", nil, "1\n2\n")]),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
    ]
    let child: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "子への依頼"),
      Fixture.tool("c1", diffs: [Fixture.diff("/outside/b.swift", "old\n", "new\n")]),
    ]
    let context = try Fixture.extract(
      root: root, children: [.init(id: "s2", entries: child)], cwd: cwd)

    XCTAssertEqual(
      context.changedFiles,
      [
        .init(path: "c.swift", addedLines: 2, removedLines: 0),
        .init(path: "/outside/b.swift", addedLines: 1, removedLines: 1),
        .init(path: "a.swift", addedLines: 2, removedLines: 1),
      ])
    XCTAssertEqual(context.totalChangedFileCount, 3)
    let block = try XCTUnwrap(context.promptBlock)
    XCTAssertTrue(block.contains("- c.swift（+2 / -0）"))
    XCTAssertFalse(block.contains("failed.swift"))
  }

  /// 変更ファイルは新しい 32 件まで、差分の行数集計は新しい 64 ブロックまでで打ち切り、集計しきれないファイルは行数不明とする。
  func testChangedFilesCapAtThirtyTwoAndDiffComputationsAtSixtyFour() throws {
    let cwd = TestScratch.caseDir.path
    var root: [HarnessEntry] = [Fixture.delivered(.human, "大量の変更")]
    for file in 0..<40 {
      for revision in 0..<3 {
        root.append(
          Fixture.tool(
            "t\(file)-\(revision)",
            diffs: [Fixture.diff("\(cwd)/f\(file).txt", "\(revision)\n", "n\n")]))
      }
    }
    let context = try Fixture.extract(root: root, cwd: cwd)

    XCTAssertEqual(context.changedFiles.count, HarnessHandoffContext.maxChangedFiles)
    XCTAssertEqual(context.totalChangedFileCount, 40)
    XCTAssertEqual(context.changedFiles.first?.path, "f39.txt")
    let known = context.changedFiles.filter { $0.addedLines != nil }
    XCTAssertEqual(
      known.map(\.path), (19...39).reversed().map { "f\($0).txt" }, "64 ブロックで丸ごと集計できた 21 件")
    XCTAssertEqual(known.first?.addedLines, 3)
    XCTAssertTrue(try XCTUnwrap(context.promptBlock).contains("- ほか 8 件"))
  }

  /// 継続可能な子は親直下で役割が現在も有効なものだけを新しい 16 件まで古い順に並べ、孫と無効な役割の子は含めない。
  func testResumableChildrenAreDirectValidRoleChildrenCappedAtSixteen() throws {
    var children: [HarnessHandoffContextFixture.Child] = (2...19).map {
      .init(id: "s\($0)", entries: [Fixture.delivered(.fromParent, "依頼 \($0)")])
    }
    children.append(.init(id: "s20", parentId: "s2", entries: []))
    children.append(.init(id: "s21", role: "removed", entries: []))
    let context = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲"), Fixture.agentStarted("s2")], children: children)

    XCTAssertEqual(context.totalResumableChildCount, 18)
    XCTAssertEqual(context.resumableChildren.map(\.id), (4...19).map { "s\($0)" })
    XCTAssertEqual(context.resumableChildren.first?.role, "worker")
    XCTAssertEqual(context.resumableChildren.first?.kind, .claude)
    let block = try XCTUnwrap(context.promptBlock)
    XCTAssertTrue(block.contains("## 継続可能な子セッション"))
    XCTAssertTrue(block.contains("- ほか 2 件"))
  }

  /// 直近の対話は新しい 6 ターンまでを古い順に並べ、中断・失敗の状態と入力種別のラベルを付け、入力は 2 KiB に切り詰める。
  func testRecentTurnsKeepSixLatestWithStatusLabelsAndBoundedInput() throws {
    var root: [HarnessEntry] = []
    for turn in 0..<5 {
      root += [
        Fixture.delivered(.human, "入力 \(turn)"), .message(text: "応答 \(turn)"),
        .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      ]
    }
    root += [
      Fixture.delivered(.childDone, "子の報告", summary: "s2 完了"), .message(text: "受領"),
      .cancelled(cause: .interrupt, waits: []),
      Fixture.delivered(.human, String(repeating: "長", count: 1_500)), .thought(text: "思考は渡さない"),
      .outcome(.failed(reason: "接続断", waits: [])),
      Fixture.delivered(.userAnswer, "はい"), .message(text: "最新の応答"),
    ]
    let context = try Fixture.extract(root: root)
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertEqual(context.recentTurnCount, HarnessHandoffContext.maxRecentTurns)
    XCTAssertFalse(block.contains("入力 1"), "古いターンは落とす")
    XCTAssertTrue(block.contains("入力 2"))
    XCTAssertTrue(block.contains("### ターン [中断]\n入力:\n[子報告（完了）] 子の報告"))
    XCTAssertTrue(block.contains("### ターン [失敗: 接続断]"))
    XCTAssertTrue(block.contains("[利用者回答] はい\n応答:\n最新の応答"))
    XCTAssertFalse(block.contains("思考は渡さない"))
    XCTAssertTrue(block.contains(HarnessHandoffContext.omissionMarker))
    let longLine = try XCTUnwrap(block.split(separator: "\n").first { $0.hasPrefix("[利用者] 長") })
    XCTAssertLessThanOrEqual(longLine.utf8.count, HarnessHandoffContext.turnInputBytes)
  }

  /// 変更ファイル・継続可能な子・ターンの 3 要素がそろった履歴で、ターンの合計が予算ぎりぎりになる長さをいくつ試しても、ヘッダと境界タグ込みで 24 KiB 以下に収まる。
  func testOutputStaysWithinLimitWhenTurnsPackAgainstBudget() throws {
    let cwd = TestScratch.caseDir.path
    let longName = String(repeating: "d", count: 200)
    let files: [HarnessEntry] = (0..<40).map { index in
      Fixture.tool("t\(index)", diffs: [Fixture.diff("\(cwd)/\(longName)\(index)", nil, "x\n")])
    }
    let children: [HarnessHandoffContextFixture.Child] = (2...20).map {
      .init(id: "s\($0)", entries: [.message(text: String(repeating: "報", count: 300))])
    }
    // 応答長を 12 文字（36 バイト）刻みで変え、詰め込んだターンの合計が予算の直下に来る長さを必ず含める。
    for responseChars in stride(from: 500, through: 1_024, by: 12) {
      var root = files
      for _ in 0..<HarnessHandoffContext.maxRecentTurns {
        root += [
          Fixture.delivered(.human, String(repeating: "入", count: 400)),
          .message(text: String(repeating: "応", count: responseChars)),
          .outcome(.completed(waits: [], reportedTo: nil, held: false)),
        ]
      }
      let context = try Fixture.extract(root: root, children: children, cwd: cwd)
      let block = try XCTUnwrap(context.promptBlock)
      XCTAssertLessThanOrEqual(
        block.utf8.count, HarnessHandoffContext.maxOutputBytes, "応答 \(responseChars) 文字")
    }
  }

  /// 本文にノンスがそのまま現れたときは、別のノンスで境界タグを作り直す（履歴内の文字列で境界を偽装させない）。
  func testBoundaryIsRegeneratedWhenNonceAppearsInBody() throws {
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "最新"), .message(text: "NONCE-A を含む応答"),
    ]
    var nonces = ["NONCE-A", "NONCE-B"].makeIterator()
    let context = try Fixture.extract(
      root: root, boundaryGenerator: { nonces.next() ?? "NONCE-C" })
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertTrue(block.contains("<<<ORBE_HANDOFF_CONTEXT boundary=\"NONCE-B\">>>"))
    XCTAssertTrue(block.hasSuffix("<<<END_ORBE_HANDOFF_CONTEXT boundary=\"NONCE-B\">>>"))
  }

  /// 変更ファイル・継続可能な子・ターンがいずれも無い履歴では追記しない。
  func testEmptyHistoryProducesNoBlock() throws {
    let context = try Fixture.extract(root: [Fixture.connected()])
    XCTAssertNil(context.promptBlock)
    XCTAssertEqual(context.recentTurnCount, 0)
    XCTAssertTrue(context.changedFiles.isEmpty && context.resumableChildren.isEmpty)
  }
}

/// 引き継ぎ文脈テスト用の保存会話と履歴エントリの組み立て。
@MainActor
enum HarnessHandoffContextFixture {
  struct Child {
    var id: String
    var parentId = "s1"
    var role: String? = "worker"
    var entries: [HarnessEntry]
  }

  static func extract(
    root: [HarnessEntry],
    children: [Child] = [],
    cwd: String = TestScratch.caseDir.path,
    target targetId: String = "s1",
    targetEntryLimit: Int? = nil,
    inProgressTurnHint: Bool = false,
    boundaryGenerator: () -> String = HarnessMessages.defaultBoundary
  ) throws -> HarnessHandoffContext {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "worker", source: .user), allowedRoles: ["worker"]))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sessions: [HarnessSavedSession] =
      [
        .init(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "fake-small", agentSessionId: "a1", entries: root)
      ]
      + children.enumerated().map { offset, child in
        .init(
          id: child.id, seq: offset + 2, kind: .claude, parentId: child.parentId, role: child.role,
          roleSource: child.role == nil ? nil : .user, model: nil, agentSessionId: "a-\(child.id)",
          entries: child.entries)
      }
    let saved = HarnessSavedConversation(
      id: UUID().uuidString, cwd: cwd, workspaceId: HarnessEngineTestSupport.defaultWorkspaceId,
      workspaceRootPath: cwd, title: "handoff", createdAt: now, updatedAt: now, closure: nil,
      sessions: sessions)
    let hub = try HarnessHub.makeResumed(
      saved: saved,
      options: HarnessEngineTestSupport.makeResumeOptions(contextProvider: provider))
    let target = try XCTUnwrap(hub.sessionList.first { $0.id == targetId })
    var source = HarnessHandoffContext.Source(
      target: target, subtreeSessions: [target] + hub.collectDescendants(of: targetId), cwd: cwd,
      contextProvider: provider, fromKind: .claude, fromModel: "fake-small")
    source.targetEntryLimit = targetEntryLimit
    source.inProgressTurnHint = inProgressTurnHint
    return HarnessHandoffContext.extract(source, boundaryGenerator: boundaryGenerator)
  }

  static func delivered(
    _ kind: HarnessDeliveryKind,
    _ shown: String,
    summary: String? = nil
  ) -> HarnessEntry {
    .delivered(items: [.init(kind: kind, summary: summary ?? shown, shown: shown)])
  }

  static func tool(
    _ id: String,
    status: HarnessToolEntryStatus = .completed,
    diffs: [HarnessACPToolContent]
  ) -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: id, title: "edit", kind: "edit", status: status, content: diffs, output: ""))
  }

  static func diff(_ path: String, _ oldText: String?, _ newText: String) -> HarnessACPToolContent {
    .diff(path: path, oldText: oldText, newText: newText)
  }

  static func agentStarted(_ child: String) -> HarnessEntry {
    .agentStarted(
      .init(
        child: child, childKind: .claude, role: "worker", roleSource: .user, skill: nil, group: nil,
        model: nil, assigned: false))
  }

  static func connected() -> HarnessEntry {
    .connected(
      .init(
        resumed: false, agent: "fake", version: "1", role: nil, roleSource: nil,
        systemPromptDelivery: .standard, tools: [], allowedSkills: nil, allowedRoles: nil,
        model: nil))
  }
}
