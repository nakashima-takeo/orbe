import Foundation
import XCTest

@testable import Orbe

/// `BodyBuilder` のテキスト予算・累積走査上限・`appendJoinedTitles`・巨大質問／ツール内容の
/// 早期打ち切り、`fallback` 孤立矢印防止、および `HarnessStreamSessionSummary.model` 無害化を守る。
extension HarnessStreamStateAndMappingTests {
  /// `BodyBuilder` のテキスト予算枯渇・累積走査上限、および巨大配列
  /// （`options`/`tools`/`allowedSkills`/`allowedRoles`/`questions`/`tool.content`）の早期打ち切りを守る。
  func testBodyBuilderTruncatedExhaustionHugeArrayCutoffAndFallbackArrow() throws {
    let sessions = [makeSummary(id: "s1", seq: 1, parentId: nil, state: .working)]
    let ctx = makeMapperContext(sessions: sessions)
    try assertBodyBuilderTextExhaustionPreventsLaterLeak(context: ctx)
    assertBodyBuilderCumulativeScanCapAndExactBoundary()
    assertAppendJoinedTitlesEarlyCutoffWithCountingSequence()
    try assertJoinedListCutoffAndFallbackArrow(context: ctx)
    try assertHugeQuestionsBoundariesAndPreJoinCutoff(context: ctx)
    try assertToolContentCutoffAndDiffPathContinuation(sessions: sessions)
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
    XCTAssertEqual(
      model.breadcrumbs.last?.modelPair, HarnessModelPairParts(model: nil, cli: "codex"),
      "model == nil では CLI 名だけを出す")

    model.inspectSession(nil)
    XCTAssertEqual(model.sessions.first { $0.id == "s1" }?.model, "claude opus")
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
    let multiLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted([.tool(multiTool)], context: ctx).items.flattenedLogs
        .first)
    XCTAssertEqual(multiLog.bodyBlocks.count, 2, "マルチバイト切り詰め後は後続テキストを受け入れない")
    XCTAssertEqual(multiLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))

    // 2. 末尾 \n 除去でバイト・行の両予算に余白が残っても、切り詰め後の後続テキストを混入させない。
    let newlineEdge = String(repeating: "a", count: maxBytes - 1) + "\nZ"
    let nlTool = HarnessToolEntry(
      id: "tn", title: "nl", kind: nil, status: .completed,
      content: [.text(newlineEdge), .text("LEAK")], output: "")
    let nlLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted([.tool(nlTool)], context: ctx).items.flattenedLogs.first
    )
    XCTAssertEqual(nlLog.bodyBlocks.count, 2, "末尾 \\n 除去で残余が出ても後続テキストを混入しない")
    XCTAssertEqual(nlLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
  }

  private func assertBodyBuilderCumulativeScanCapAndExactBoundary() {
    let scanCap = HarnessStreamEntryMapper.maxBodyScanScalars
    // 1. 60 ブロック分割の U+007F 連打で累積走査上限に到達したら後続を O(1) 遮断する。
    var noisyBuilder = HarnessStreamEntryMapper.BodyBuilder()
    let chunk = String(repeating: "\u{007F}", count: 10_000)
    for _ in 0..<60 {
      noisyBuilder.appendCode(chunk)
    }
    noisyBuilder.appendCode("TAIL-MUST-NOT-LEAK")
    XCTAssertEqual(
      noisyBuilder.build(), [.detailLine(.key(.harnessLogBodyTruncated))],
      "60 ブロック分割の無視スカラ連打でも累積走査上限到達後は後続を遮断し省略通知のみ残す")

    // 2. ちょうど上限を使い切った時点では truncated を立てず、次非空ブロックでのみ truncated にする。
    let half = String(repeating: "\u{007F}", count: scanCap / 2)
    var exactBuilder = HarnessStreamEntryMapper.BodyBuilder()
    exactBuilder.appendCode(half)
    exactBuilder.appendCode(half)
    XCTAssertEqual(exactBuilder.remainingScanScalars, 0)
    XCTAssertFalse(exactBuilder.canAcceptText)
    XCTAssertTrue(exactBuilder.build().isEmpty, "ちょうど上限使い切り時は省略通知を出さない")

    exactBuilder.appendCode("")
    XCTAssertTrue(exactBuilder.build().isEmpty, "使い切り後の空ブロックでは省略通知を出さない")

    exactBuilder.appendCode("next")
    XCTAssertEqual(
      exactBuilder.build(), [.detailLine(.key(.harnessLogBodyTruncated))],
      "使い切り後の次非空ブロックでのみ省略通知を付ける")
  }

  private func assertAppendJoinedTitlesEarlyCutoffWithCountingSequence() {
    // 1. limit 打ち切り: 累積スカラが limit に達した時点で Sequence 読出を止める。
    let limitSeq = CountingStringSequence(count: 500) { "item-\($0)" }
    var limitBuilder = HarnessStreamEntryMapper.BodyBuilder()
    limitBuilder.appendJoinedTitles(limitSeq, key: .harnessLogDetailTools, limit: 20)
    XCTAssertEqual(limitSeq.counter.reads, 3, "limit 到達時に残余要素を読まず早期打ち切りする")
    XCTAssertEqual(
      limitBuilder.build(),
      [.detailLine(.formatString(.harnessLogDetailTools, "item-0, item-1, item"))])

    // 2. maxItems 打ち切り: 空文字連打で文字数が増えなくても max(limit * 2, 64) で打ち切る。
    let maxItemsSeq = CountingStringSequence(count: 500) { _ in "\u{0007}" }
    var maxItemsBuilder = HarnessStreamEntryMapper.BodyBuilder()
    maxItemsBuilder.appendJoinedTitles(
      maxItemsSeq, key: .harnessLogDetailTools, separator: "", limit: 20)
    XCTAssertEqual(maxItemsSeq.counter.reads, 65, "maxItems (64) 超の読出で早期打ち切りする")

    // 3. !canAcceptBlock 打ち切り: ブロック上限到達後は 1 要素も読まずに省略通知を立てる。
    let fullSeq = CountingStringSequence(count: 500) { "tool-\($0)" }
    var fullBuilder = HarnessStreamEntryMapper.BodyBuilder()
    for idx in 0..<HarnessStreamEntryMapper.maxBodyBlocks {
      fullBuilder.appendDetailLine(.raw("d-\(idx)"))
    }
    fullBuilder.appendJoinedTitles(fullSeq, key: .harnessLogDetailTools)
    XCTAssertEqual(fullSeq.counter.reads, 0, "!canAcceptBlock 時は 1 要素も読まない")
    XCTAssertEqual(fullBuilder.build().last, .detailLine(.key(.harnessLogBodyTruncated)))
  }

  private func assertJoinedListCutoffAndFallbackArrow(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let manyOptions = (0..<2_000).map {
      HarnessACPSelectOption(value: "model-\($0)", name: "Model \($0)")
    }
    let listedEntry = HarnessModelEntry(
      result: .listed, requested: nil, current: "m0", options: manyOptions, error: nil)
    let fallbackEntry = HarnessModelEntry(
      result: .fallback, requested: nil, current: "m-cur", options: [], error: nil)
    let hugeTools = (0..<2_000).map { "tool-\($0)" }
    let hugeSkills = (0..<2_000).map { "skill-\($0)" }
    let hugeRoles = (0..<2_000).map { "role-\($0)" }
    let connectedEntry = HarnessConnectedEntry(
      resumed: true, agent: "claude", version: "1.0", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: hugeTools,
      allowedSkills: hugeSkills, allowedRoles: hugeRoles, model: "m0")
    let modelItems = HarnessStreamEntryMapper.mapCommitted(
      [.model(listedEntry), .model(fallbackEntry), .connected(connectedEntry)],
      context: ctx
    ).items
    let listedLog = try unwrapLog(modelItems[0])
    assertDetailLineJoined(
      in: listedLog.bodyBlocks, key: .harnessLogDetailModelOptions, prefix: "model-0, model-1")
    XCTAssertEqual(
      try unwrapLog(modelItems[1]).main, .raw("m-cur"),
      "fallback で requested == nil のとき先頭に孤立矢印を残さない")
    let connectedLog = try unwrapLog(modelItems[2])
    assertDetailLineJoined(
      in: connectedLog.bodyBlocks, key: .harnessLogDetailTools, prefix: "tool-0, tool-1")
    assertDetailLineJoined(
      in: connectedLog.bodyBlocks, key: .harnessLogDetailAllowedSkills, prefix: "skill-0, skill-1")
    assertDetailLineJoined(
      in: connectedLog.bodyBlocks, key: .harnessLogDetailAllowedRoles, prefix: "role-0, role-1")
  }

  private func assertDetailLineJoined(
    in blocks: [HarnessStreamLogItem.BodyBlock],
    key expectedKey: L10nKey,
    prefix: String
  ) {
    let matched = blocks.first {
      if case .detailLine(.formatString(let key, _)) = $0 { return key == expectedKey }
      return false
    }
    guard case .detailLine(.formatString(_, let joined))? = matched else {
      return XCTFail("\(expectedKey) の detailLine が返っていない")
    }
    XCTAssertLessThanOrEqual(joined.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
    XCTAssertTrue(joined.hasPrefix(prefix))
  }

  private func assertHugeQuestionsBoundariesAndPreJoinCutoff(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    // 1. 単一質問 600 選択肢: 400 行上限で打ち切り、省略通知を付ける。
    let opts600 = (0..<600).map { HarnessUserQuestionOption(label: "O\($0)", description: "d") }
    let singleHuge = HarnessUserQuestion(
      question: "Q0", header: "H0", options: opts600, multiSelect: false)
    let singleLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q-single", questions: [singleHuge])], context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(singleLog.bodyBlocks.count, 2)
    XCTAssertEqual(singleLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    if case .prose(let prose) = singleLog.bodyBlocks[0] {
      XCTAssertEqual(
        prose.split(separator: "\n", omittingEmptySubsequences: false).count,
        HarnessStreamEntryMapper.maxBodyTextLines)
    } else {
      XCTFail("先頭は prose ブロックが期待される")
    }

    // 2. 400 行ちょうど＋末尾空質問では偽省略通知を出さず、末尾非空質問でのみ省略通知を付ける。
    let exactOpts = (0..<(HarnessStreamEntryMapper.maxBodyTextLines - 2)).map {
      HarnessUserQuestionOption(label: "E\($0)", description: "")
    }
    let fullQuestion = HarnessUserQuestion(
      question: "Q-exact", header: "H-exact", options: exactOpts, multiSelect: false)
    let emptyQuestion = HarnessUserQuestion(
      question: "", header: "", options: [], multiSelect: false)
    let withEmptyTail = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q-empty-tail", questions: [fullQuestion, emptyQuestion])],
        context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(
      withEmptyTail.bodyBlocks.count, 1, "予算満杯後の末尾空質問では偽の省略通知を付けない")

    let extraQuestion = HarnessUserQuestion(
      question: "Q-extra", header: "", options: [], multiSelect: false)
    let withNonEmptyTail = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q-nonempty-tail", questions: [fullQuestion, extraQuestion])],
        context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(withNonEmptyTail.bodyBlocks.count, 2)
    XCTAssertEqual(withNonEmptyTail.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))

    // 3. 巨大 options の結合前バイト上限・走査上限打ち切り（#3）。
    try assertAskUserLargeOptionsPreJoinCutoff(context: ctx)
  }

  private func assertAskUserLargeOptionsPreJoinCutoff(
    context ctx: HarnessStreamEntryMapper.Context
  ) throws {
    let wideLabel = String(repeating: "W", count: 4_096)
    let byteHeavyOpts = (0..<40).map {
      HarnessUserQuestionOption(label: "\(wideLabel)-\($0)", description: "desc")
    }
    let byteHeavyQ = HarnessUserQuestion(
      question: "Q", header: "H", options: byteHeavyOpts, multiSelect: false)
    let byteLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q-bytes", questions: [byteHeavyQ])], context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(byteLog.bodyBlocks.count, 2)
    XCTAssertEqual(byteLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    if case .prose(let prose) = byteLog.bodyBlocks[0] {
      XCTAssertLessThanOrEqual(prose.utf8.count, HarnessStreamEntryMapper.maxBodyTextBytes)
    } else {
      XCTFail("先頭は prose ブロックが期待される")
    }

    let noisyLabel = String(repeating: "\u{007F}", count: 20_000)
    let scanHeavyOpts =
      (0..<35).map { _ in HarnessUserQuestionOption(label: noisyLabel, description: "") }
      + [HarnessUserQuestionOption(label: "TAIL-OPTION", description: "")]
    let scanHeavyQ = HarnessUserQuestion(
      question: "", header: "", options: scanHeavyOpts, multiSelect: false)
    let scanLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [.askUserAccepted(question: "q-scan", questions: [scanHeavyQ])], context: ctx
      ).items.flattenedLogs.first)
    XCTAssertEqual(scanLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
    let joinedProse = scanLog.bodyBlocks.compactMap { block -> String? in
      if case .prose(let text) = block { return text }
      return nil
    }.joined()
    XCTAssertFalse(joinedProse.contains("TAIL-OPTION"), "走査上限到達で後続選択肢を打ち切る")
  }

  private func assertToolContentCutoffAndDiffPathContinuation(
    sessions: [HarnessStreamSessionSummary]
  ) throws {
    let counter = SequenceReadCounter()
    let countingCtx = HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
      activeGroups: [], activeInquiries: [], sessionWaits: [],
      markdownBlocks: { PrCommentMarkdown.blocks($0, style: .harnessStream) },
      diffResult: { oldText, newText in
        counter.reads += 1
        return HarnessDiffBuilder.build(oldText: oldText, newText: newText)
      }
    )
    try assertSixteenDiffsWithEmptyTextAndHundredDiffs(counter: counter, context: countingCtx)
    try assertSixteenTextsWithTrailingDiffCollectsPath(counter: counter, context: countingCtx)
  }

  private func assertSixteenDiffsWithEmptyTextAndHundredDiffs(
    counter: SequenceReadCounter,
    context countingCtx: HarnessStreamEntryMapper.Context
  ) throws {
    let diffs16 = (0..<HarnessStreamEntryMapper.maxBodyBlocks).map {
      HarnessACPToolContent.diff(path: "f\($0).swift", oldText: "a\n", newText: "b\n")
    }
    let exactWithEmpty = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "td-empty", title: "edit", kind: "edit", status: .completed,
              content: diffs16 + [.text("")], output: ""))
        ],
        context: countingCtx
      ).items.flattenedLogs.first)
    XCTAssertEqual(counter.reads, HarnessStreamEntryMapper.maxBodyBlocks)
    XCTAssertEqual(exactWithEmpty.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks)
    XCTAssertNotEqual(
      exactWithEmpty.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)),
      "16 .diff の直後に空 .text(\"\") が続いても誤省略通知を出さない")

    counter.reads = 0
    let manyDiffs = (0..<100).map {
      HarnessACPToolContent.diff(path: "f\($0).swift", oldText: "a\n", newText: "b\n")
    }
    let diffLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "td-many", title: "edit", kind: "edit", status: .completed,
              content: manyDiffs, output: ""))
        ],
        context: countingCtx
      ).items.flattenedLogs.first)
    XCTAssertEqual(counter.reads, HarnessStreamEntryMapper.maxBodyBlocks)
    XCTAssertEqual(diffLog.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks + 1)
    XCTAssertEqual(diffLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
  }

  private func assertSixteenTextsWithTrailingDiffCollectsPath(
    counter: SequenceReadCounter,
    context countingCtx: HarnessStreamEntryMapper.Context
  ) throws {
    counter.reads = 0
    let texts16 = (0..<HarnessStreamEntryMapper.maxBodyBlocks).map {
      HarnessACPToolContent.text("line-\($0)")
    }
    let tailDiffLog = try XCTUnwrap(
      HarnessStreamEntryMapper.mapCommitted(
        [
          .tool(
            .init(
              id: "td-tail", title: "apply", kind: nil, status: .completed,
              content: texts16 + [.diff(path: "src/Tail.swift", oldText: "a\n", newText: "b\n")],
              output: ""))
        ],
        context: countingCtx
      ).items.flattenedLogs.first)
    XCTAssertEqual(counter.reads, 0, "ブロック上限超過後の .diff 本体は diff 計算を実行しない")
    XCTAssertEqual(tailDiffLog.verb, .raw("Edit"), "16 .text 後の末尾 .diff でも Edit 動詞を拾う")
    XCTAssertEqual(tailDiffLog.main, .raw("apply  src/Tail.swift"), "末尾 .diff のパスを main へ反映する")
    XCTAssertEqual(tailDiffLog.bodyBlocks.count, HarnessStreamEntryMapper.maxBodyBlocks + 1)
    XCTAssertEqual(tailDiffLog.bodyBlocks.last, .detailLine(.key(.harnessLogBodyTruncated)))
  }
}

private final class SequenceReadCounter {
  var reads = 0
}

private struct CountingStringSequence: Sequence {
  let count: Int
  let counter = SequenceReadCounter()
  let makeElement: (Int) -> String

  func makeIterator() -> Iterator {
    Iterator(count: count, counter: counter, makeElement: makeElement)
  }

  struct Iterator: IteratorProtocol {
    let count: Int
    let counter: SequenceReadCounter
    let makeElement: (Int) -> String
    var index = 0

    mutating func next() -> String? {
      guard index < count else { return nil }
      counter.reads += 1
      let value = makeElement(index)
      index += 1
      return value
    }
  }
}
