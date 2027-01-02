import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessHandoffContextTests {
  func testChildTargetUsesOnlyItsSubtreeWithChildHeader() throws {
    let cwd = TestScratch.caseDir.path
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "親の依頼"),
      Fixture.tool("p1", diffs: [Fixture.diff("\(cwd)/parent.swift", nil, "p\n")]),
      Fixture.agentStarted("s2"),
      Fixture.agentStarted("s3"),
    ]
    let child: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "子への依頼"),
      Fixture.tool("c1", diffs: [Fixture.diff("\(cwd)/child.swift", nil, "c\n")]),
      Fixture.agentStarted("s4"),
      .message(text: "子の応答"),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
    ]
    let sibling: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "兄弟への依頼"),
      Fixture.tool("b1", diffs: [Fixture.diff("\(cwd)/sibling.swift", nil, "b\n")]),
    ]
    let grandchild: [HarnessEntry] = [
      Fixture.delivered(.fromParent, "孫への依頼"),
      Fixture.tool("g1", diffs: [Fixture.diff("\(cwd)/grand.swift", nil, "g\n")]),
      .message(text: "孫の応答"),
    ]
    let context = try Fixture.extract(
      root: root,
      children: [
        .init(id: "s2", agent: nil, entries: child),
        .init(id: "s3", entries: sibling),
        .init(id: "s4", parentId: "s2", agent: nil, entries: grandchild),
      ],
      cwd: cwd, target: "s2")
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertEqual(Set(context.changedFiles.map(\.path)), ["child.swift", "grand.swift"])
    XCTAssertEqual(context.resumableChildren.map(\.id), ["s4"])
    XCTAssertNil(context.resumableChildren.first?.agent)
    XCTAssertTrue(block.contains("# 引き継ぎコンテキスト（別 CLI からの子セッション引き継ぎ）"))
    XCTAssertTrue(block.contains("この会話の子セッション s2は claude"))
    XCTAssertTrue(block.contains("- s4（CLI: claude、モデル: 既定モデル）"))
    XCTAssertTrue(block.contains("[親セッションからの指示] 子への依頼"))
    for foreign in ["親の依頼", "兄弟への依頼", "parent.swift", "sibling.swift"] {
      XCTAssertFalse(block.contains(foreign), "サブツリーの外の履歴を含めない: \(foreign)")
    }
  }

  func testEntryLimitExcludesResentTurnAndAnOpenTurnListsCompletedSteps() throws {
    let cwd = TestScratch.caseDir.path
    let root: [HarnessEntry] = [
      Fixture.delivered(.human, "完了した依頼"),
      .message(text: "完了した応答"),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      Fixture.delivered(.human, "途中の依頼"),
      Fixture.tool("t1", diffs: [Fixture.diff("\(cwd)/a.swift", nil, "a\n")]),
    ]

    let limited = try Fixture.extract(root: root, cwd: cwd, targetEntryLimit: 3)
    let limitedBlock = try XCTUnwrap(limited.promptBlock)
    XCTAssertEqual(limited.recentTurnCount, 1)
    XCTAssertTrue(limitedBlock.contains("[利用者] 完了した依頼"))
    XCTAssertFalse(limitedBlock.contains("途中の依頼"), "送り直すターンは文脈に入れない")
    XCTAssertTrue(limited.changedFiles.isEmpty)

    let inProgress = try Fixture.extract(root: root, cwd: cwd, targetEntryLimit: root.count)
    let inProgressBlock = try XCTUnwrap(inProgress.promptBlock)
    XCTAssertTrue(
      inProgressBlock.contains(
        "### ターン [途中引き継ぎ]\n入力:\n[利用者] 途中の依頼\n応答:\n実行済みのステップ:\n- "),
      "実行済みのステップを並べる")
    XCTAssertEqual(inProgress.changedFiles.map(\.path), ["a.swift"])
  }

  func testAnUnfinishedTurnKeepsItsLatestWordsStepsAndStoppedTools() throws {
    func command(_ title: String, _ status: HarnessToolEntryStatus) -> HarnessEntry {
      .tool(
        HarnessToolEntry(
          id: title, title: title, kind: "execute", status: status, content: [], output: ""))
    }
    let words = String(repeating: "古い説明。", count: 400)
    var root: [HarnessEntry] = [
      Fixture.delivered(.human, "途中の依頼"), .message(text: words + "直前の説明"),
    ]
    root += (1...8).map { command("手順 \($0)", $0 == 5 ? .failed : .completed) }
    root += [.message(text: "最後の一言"), command("手順 9", .unknown)]
    let expected =
      "最後の一言\n\n実行済みのステップ:\n"
      + (3...8).map { "- Bash 手順 \($0)\($0 == 5 ? "（失敗）" : "")\n" }.joined() + "- Bash 手順 9（途中で停止）"

    let failedSwitch = HarnessEntry.outcome(
      .cancelled(cause: .modelSwitchFailed, waits: [.child("s2")]))
    let compact = [
      Fixture.delivered(.human, "/compact"), .outcome(.cancelled(cause: .interrupt)),
    ]
    for boundaries in [
      [], [failedSwitch], [failedSwitch, .cancelled(cause: .exit, waits: [.child("s2")])],
      [failedSwitch, Fixture.delivered(.human, "次"), .outcome(.cancelled(cause: .interrupt))],
    ] {
      let entries = root + boundaries
      let block = try XCTUnwrap(
        try Fixture.extract(root: entries, targetEntryLimit: entries.count).promptBlock)
      XCTAssertTrue(block.contains("### ターン [途中引き継ぎ]\n入力:\n[利用者] 途中の依頼\n応答:\n（ここまで省略）…\n"))
      XCTAssertTrue(block.contains("直前の説明\n" + expected), block)
    }

    for boundaries in [
      [.outcome(.cancelled(cause: .interrupt))],
      [failedSwitch, .cancelled(cause: .interrupt, waits: [.child("s2")])],
      [failedSwitch] + compact,
    ] {
      let interrupted = root + boundaries
      let block = try XCTUnwrap(
        try Fixture.extract(root: interrupted, targetEntryLimit: interrupted.count).promptBlock)
      XCTAssertTrue(block.contains("### ターン [中断]\n入力:\n[利用者] 途中の依頼"), block)
      XCTAssertFalse(block.contains("実行済みのステップ"))
    }
  }

  func testResumableChildrenIncludeAgentlessAndFollowDepthBoundary() throws {
    let underAgent = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")],
      children: [
        .init(id: "s2", entries: [Fixture.delivered(.fromParent, "子への依頼")]),
        .init(id: "s3", parentId: "s2", agent: nil, entries: []),
        .init(id: "s4", parentId: "s2", entries: []),
      ],
      target: "s2")
    XCTAssertEqual(underAgent.resumableChildren.map(\.id), ["s3", "s4"])

    let deepestDepth = HarnessSession.maxNestingDepth
    let chain = (2...(deepestDepth + 2)).map { index in
      Fixture.Child(id: "s\(index)", parentId: "s\(index - 1)", agent: nil, entries: [])
    }
    let deepest = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")], children: chain, target: "s\(deepestDepth + 1)")
    XCTAssertTrue(deepest.resumableChildren.isEmpty, "深さ 10 は子を続行できない")
    let parentOfDeepest = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")], children: chain, target: "s\(deepestDepth)")
    XCTAssertEqual(parentOfDeepest.resumableChildren.map(\.id), ["s\(deepestDepth + 1)"])
  }
}
