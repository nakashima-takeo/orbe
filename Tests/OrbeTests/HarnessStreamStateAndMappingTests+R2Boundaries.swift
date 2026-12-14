import Foundation
import XCTest

@testable import Orbe

/// `BodyBuilder` テキスト予算枯渇後の O(1) 打ち切り、巨大配列の早期打ち切り、
/// `fallback` 孤立矢印防止、および `HarnessStreamSessionSummary.model` の一元無害化を守る。
extension HarnessStreamStateAndMappingTests {
  /// `BodyBuilder` の `result.truncated` 後にマルチバイト端数・末尾 `\n` 除去による残余があっても
  /// 後続テキストを混入させず、巨大配列（`options`/`tools`/`questions`/`tool.content`）も早期打ち切りする。
  func testBodyBuilderTruncatedExhaustionHugeArrayCutoffAndFallbackArrow() throws {
    let sessions = [makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)]
    let ctx = makeMapperContext(sessions: sessions)
    try assertBodyBuilderTextExhaustionPreventsLaterLeak(context: ctx)
    try assertJoinedListCutoffAndFallbackArrow(context: ctx)
    try assertHugeQuestionsAndDiffsCutOffEarly(sessions: sessions, context: ctx)
  }

  /// `HarnessStreamSessionSummary.model` は初期化時に一元無害化され、空落ち時は `nil` となり、
  /// ストリームメタ行およびパンくずメタへ危険文字や孤立スラッシュを流さない。
  func testSessionSummaryModelSanitizesAtInitAndDropsBlankToNil() throws {
    let dirty = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "\u{1B}[31mclaude\u{202E}\nopus\u{E0041}\u{1B}[0m",
      state: .working, isConnected: true)
    XCTAssertEqual(dirty.model, "claude opus")

    let blankOnly = HarnessStreamSessionSummary(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
      model: " \u{202E}\u{001B}[31m\n\u{0007}\u{E0041} ",
      state: .idle, isConnected: true)
    XCTAssertNil(blankOnly.model, "制御文字・Bidi・空白のみのモデル名は nil へ正規化する")

    let emptyModel = HarnessStreamSessionSummary(
      id: "s3", seq: 3, kind: .agy, parentId: "s1", role: "rev", roleSource: .user,
      model: "", state: .idle, isConnected: true)
    XCTAssertNil(emptyModel.model)

    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [dirty, blankOnly],
      entriesBySession: ["s1": [], "s2": []],
      inspectedSessionId: "s2"
    )
    XCTAssertNil(model.displayedSessionMeta?.model)
    XCTAssertEqual(model.breadcrumbs.last?.meta, "codex", "model == nil で孤立スラッシュを出さない")

    model.inspectSession(nil)
    XCTAssertEqual(model.displayedSessionMeta?.model, "claude opus")
  }

  private func assertBodyBuilderTextExhaustionPreventsLaterLeak(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let maxBytes = HarnessStreamEntryMapper.maxBodyTextBytes
    // 1. マルチバイト切り詰め後に 1B の端数が残っても後続テキストブロックを混入させない。
    let multiOver = String(repeating: "あ", count: maxBytes / 3 + 1)
    let multiTool = HarnessToolEntry(
      id: "tm", title: "multi", kind: nil, status: .completed,
      content: [.text(multiOver), .text("L")], output: "X")
    let multiLog = try unwrapLog(
      HarnessStreamEntryMapper.mapCommitted([.tool(multiTool)], context: ctx).items[0])
    XCTAssertEqual(multiLog.bodyBlocks.count, 2, "マルチバイト切り詰め後は後続テキストを受け入れない")
    XCTAssertEqual(multiLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))

    // 2. 末尾 \n 除去でバイト・行の両予算に余白が残っても、切り詰め後の後続テキストを混入させない。
    let newlineEdge = String(repeating: "a", count: maxBytes - 1) + "\nZ"
    let nlTool = HarnessToolEntry(
      id: "tn", title: "nl", kind: nil, status: .completed,
      content: [.text(newlineEdge), .text("LEAK")], output: "")
    let nlLog = try unwrapLog(
      HarnessStreamEntryMapper.mapCommitted([.tool(nlTool)], context: ctx).items[0])
    XCTAssertEqual(nlLog.bodyBlocks.count, 2, "末尾 \\n 除去で残余が出ても後続テキストを混入しない")
    XCTAssertEqual(nlLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
  }

  private func assertJoinedListCutoffAndFallbackArrow(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    // 1. mapModel の巨大 options と requested == nil の .fallback 孤立矢印防止。
    let manyOptions = (0..<2_000).map {
      HarnessACPSelectOption(value: "model-\($0)", name: "Model \($0)")
    }
    let listedEntry = HarnessModelEntry(
      result: .listed, requested: nil, current: "m0", options: manyOptions, error: nil)
    let fallbackEntry = HarnessModelEntry(
      result: .fallback, requested: nil, current: "m-cur", options: [], error: nil)
    let hugeTools = (0..<2_000).map { "tool-\($0)" }
    let connectedEntry = HarnessConnectedEntry(
      resumed: true, agent: "claude", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: hugeTools,
      allowedSkills: hugeTools, allowedRoles: hugeTools, model: "m0")
    let modelItems = HarnessStreamEntryMapper.mapCommitted(
      [.model(listedEntry), .model(fallbackEntry), .connected(connectedEntry)],
      context: ctx
    ).items
    let listedLog = try unwrapLog(modelItems[0])
    if case .detailLine(.formatString(.harnessLogDetailModelOptions, let joined)) =
      listedLog.bodyBlocks.last
    {
      XCTAssertLessThanOrEqual(joined.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
      XCTAssertTrue(joined.hasPrefix("model-0, model-1"))
    } else {
      XCTFail("モデル選択肢一覧の detailLine が返っていない")
    }
    XCTAssertEqual(
      try unwrapLog(modelItems[1]).main, .raw("m-cur"),
      "fallback で requested == nil のとき先頭に孤立矢印を残さない")
    let connectedLog = try unwrapLog(modelItems[2])
    if case .detailLine(.formatString(.harnessLogDetailTools, let toolsJoined)) =
      connectedLog.bodyBlocks.first(where: {
        if case .detailLine(.formatString(.harnessLogDetailTools, _)) = $0 { return true }
        return false
      })
    {
      XCTAssertLessThanOrEqual(
        toolsJoined.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
      XCTAssertTrue(toolsJoined.hasPrefix("tool-0, tool-1"))
    } else {
      XCTFail("connected の tools detailLine が返っていない")
    }
  }

  private func assertHugeQuestionsAndDiffsCutOffEarly(
    sessions: [HarnessStreamSessionSummary],
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    // 1. mapAskUserAccepted の巨大質問・選択肢配列が上限で打ち切られ省略通知が付く。
    let hugeOpts = (0..<600).map { HarnessUserQuestionOption(label: "O\($0)", description: "d") }
    let hugeQuestions = (0..<50).map {
      HarnessUserQuestion(
        question: "Q\($0)", header: "H\($0)", options: hugeOpts, multiSelect: false)
    }
    let askLog = try unwrapLog(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q1", questions: hugeQuestions)], context: ctx
      ).items[0])
    XCTAssertEqual(askLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    XCTAssertLessThanOrEqual(askLog.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks + 1)

    // 3. buildToolContent の巨大 diff 配列はブロック上限到達後に diff 計算を打ち切る。
    var diffCalls = 0
    let countingCtx = HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
      activeGroups: [], activeInquiries: [], sessionWaits: [],
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
      diffResult: { oldText, newText in
        diffCalls += 1
        return HarnessDiffBuilder.build(oldText: oldText, newText: newText)
      }
    )
    let manyDiffs = (0..<100).map {
      HarnessACPToolContent.diff(path: "f\($0).swift", oldText: "a\n", newText: "b\n")
    }
    let diffLog = try unwrapLog(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "td", title: "edit", kind: "edit", status: .completed,
              content: manyDiffs, output: ""))
        ],
        context: countingCtx
      ).items[0])
    XCTAssertEqual(diffCalls, HarnessStreamEntryMapper.maxBodyBlocks)
    XCTAssertEqual(diffLog.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks + 1)
    XCTAssertEqual(diffLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
  }
}
