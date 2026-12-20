import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 子セッションの引き継ぎ（対象のサブツリーだけからの抽出・子向けのヘッダ・役割なしの子・親からの指示のラベル）と、
/// 枠切れの扱い（文脈に使う先頭件数・途中引き継ぎのターン）を守る。
///
/// 壊れると何が起きるか: 子へ渡す引き継ぎ文脈に親や兄弟の履歴が混ざる、子の引き継ぎを親の引き継ぎと書く、
/// 役割なしの孫を続行できない子として落とす、送り直すターンが引き継ぎ文脈にも入って二重になる、途中まで進めた
/// 作業の手順が新しい CLI へ伝わらない。
extension HarnessHandoffContextTests {
  /// 子を対象にすると、その子と子孫の履歴だけから抽出し、ヘッダで子セッションの引き継ぎと示す。役割なしの子の下の
  /// 役割なしの孫も続行できる子として並べ、親からの指示はそのラベルで示す。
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
        .init(id: "s2", role: nil, entries: child),
        .init(id: "s3", entries: sibling),
        .init(id: "s4", parentId: "s2", role: nil, entries: grandchild),
      ],
      cwd: cwd, target: "s2")
    let block = try XCTUnwrap(context.promptBlock)

    XCTAssertEqual(Set(context.changedFiles.map(\.path)), ["child.swift", "grand.swift"])
    XCTAssertEqual(context.resumableChildren.map(\.id), ["s4"])
    XCTAssertNil(context.resumableChildren.first?.role)
    XCTAssertTrue(block.contains("# 引き継ぎコンテキスト（別 CLI からの子セッション引き継ぎ）"))
    XCTAssertTrue(block.contains("この会話の子セッション s2は claude"))
    XCTAssertTrue(block.contains("- s4（CLI: claude、モデル: 既定モデル）"))
    XCTAssertTrue(block.contains("[親セッションからの指示] 子への依頼"))
    for foreign in ["親の依頼", "兄弟への依頼", "parent.swift", "sibling.swift"] {
      XCTAssertFalse(block.contains(foreign), "サブツリーの外の履歴を含めない: \(foreign)")
    }
  }

  /// 文脈に使う先頭件数を指定すると、送り直すターンを文脈から除く。途中引き継ぎの指定では、末尾の未完ターンを
  /// 途中引き継ぎと示し、応答の代わりに実行済みのステップを並べる（復元で足される中断の記録は先頭件数で除く）。
  func testEntryLimitExcludesResentTurnAndInProgressHintListsCompletedSteps() throws {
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

    let open = try XCTUnwrap(
      try Fixture.extract(root: root, cwd: cwd, targetEntryLimit: root.count).promptBlock)
    XCTAssertTrue(open.contains("### ターン\n入力:\n[利用者] 途中の依頼\n応答:\n（なし）"))

    let inProgress = try Fixture.extract(
      root: root, cwd: cwd, targetEntryLimit: root.count, inProgressTurnHint: true)
    let inProgressBlock = try XCTUnwrap(inProgress.promptBlock)
    XCTAssertTrue(
      inProgressBlock.contains(
        "### ターン [途中引き継ぎ]\n入力:\n[利用者] 途中の依頼\n応答:\n実行済みのステップ:\n- "),
      "実行済みのステップを並べる")
    XCTAssertEqual(inProgress.changedFiles.map(\.path), ["a.swift"])
  }

  /// 役割ありの対象からも役割なしの子を続行できる子に並べ、深さ上限の対象は子を起動できないので並べない。
  func testResumableChildrenIncludeRolelessAndFollowDepthBoundary() throws {
    let underRole = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")],
      children: [
        .init(id: "s2", entries: [Fixture.delivered(.fromParent, "子への依頼")]),
        .init(id: "s3", parentId: "s2", role: nil, entries: []),
        .init(id: "s4", parentId: "s2", entries: []),
      ],
      target: "s2")
    XCTAssertEqual(underRole.resumableChildren.map(\.id), ["s3", "s4"])

    let deepestDepth = HarnessSession.maxNestingDepth
    let chain = (2...(deepestDepth + 2)).map { index in
      Fixture.Child(id: "s\(index)", parentId: "s\(index - 1)", role: nil, entries: [])
    }
    let deepest = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")], children: chain, target: "s\(deepestDepth + 1)")
    XCTAssertTrue(deepest.resumableChildren.isEmpty, "深さ 10 は子を続行できない")
    let parentOfDeepest = try Fixture.extract(
      root: [Fixture.delivered(.human, "委譲")], children: chain, target: "s\(deepestDepth)")
    XCTAssertEqual(parentOfDeepest.resumableChildren.map(\.id), ["s\(deepestDepth + 1)"])
  }
}
