import Foundation
import XCTest

@testable import Orbe

@MainActor
final class HarnessStreamSpacingTests: OrbeTestCase {
  func testMarkdownBlockPairsBindSubordinatesAndPreserveThematicBreakBoundaries() {
    let paragraph = block("段落の本文")
    let list = block("- 項目")
    let code = block("```\nlet x = 1\n```")
    let table = block("| A |\n| --- |\n| 1 |")
    let quote = block("> 引用")
    let heading2 = block("## 大見出し")
    let heading3 = block("### 小見出し")
    let rule = block("---")

    let paragraphGap = gap(after: paragraph, before: paragraph)
    XCTAssertLessThan(gap(after: paragraph, before: list), paragraphGap, "段落に続く箇条書きは近くに置く")
    for frame in [code, table, quote] {
      XCTAssertLessThan(gap(after: paragraph, before: frame), paragraphGap, "段落に続く枠は近くに置く")
      XCTAssertEqual(gap(after: frame, before: paragraph), paragraphGap, "枠の後ろの段落は通常の切れ目に戻る")
      XCTAssertEqual(gap(after: frame, before: code), paragraphGap, "枠どうしは通常の切れ目で分ける")
    }
    XCTAssertEqual(gap(after: list, before: paragraph), paragraphGap, "箇条書きの後ろの段落は通常の切れ目に戻る")

    XCTAssertLessThan(
      gap(after: heading2, before: heading3), gap(after: paragraph, before: heading3))
    XCTAssertLessThan(
      gap(after: heading2, before: paragraph), gap(after: paragraph, before: heading2))
    XCTAssertEqual(gap(after: heading2, before: list), gap(after: heading2, before: paragraph))
    for frame in [code, table, quote] {
      XCTAssertGreaterThan(
        gap(after: heading2, before: frame), gap(after: heading2, before: paragraph),
        "見出し直後の枠は行の高さの空きが無い分を補う")
    }

    for neighbor in [paragraph, heading2, code] {
      XCTAssertEqual(gap(after: neighbor, before: rule), paragraphGap, "水平線の前は相手を問わず段落間と同じ")
      XCTAssertEqual(gap(after: rule, before: neighbor), paragraphGap, "水平線の後ろは相手を問わず段落間と同じ")
    }
    XCTAssertEqual(
      gap(after: rule, before: paragraph, inListItem: true), paragraphGap,
      "箇条書きの項目内の水平線も外と同じ切れ目を保つ")
  }

  func testMarkdownListSpacingSeparatesFrameEndingItemsAndNestsTighterInsideItems() {
    let paragraph = block("項目内の段落")
    let list = block("- 入れ子")
    let code = block("```\nlet x = 1\n```")
    let table = block("| A |\n| --- |\n| 1 |")
    let quote = block("> 引用")
    let heading3 = block("### 見出し")

    let paragraphGap = gap(after: paragraph, before: paragraph)
    let textItem = listItem([paragraph])
    let tightGaps = listItemTopGaps(of: bulletList(isTight: true, [textItem, textItem]))
    let looseGaps = listItemTopGaps(of: bulletList(isTight: false, [textItem, textItem]))
    let tightGap = tightGaps[1]
    let looseGap = looseGaps[1]
    XCTAssertEqual(tightGaps[0], 0, "先頭項目の上余白は 0")
    XCTAssertEqual(looseGaps[0], 0, "間を空けた箇条書きでも先頭項目の上余白は 0")
    XCTAssertLessThan(tightGap, paragraphGap, "詰めた箇条書きの項目間は段落間より狭い")
    XCTAssertEqual(looseGap, paragraphGap, "間を空けた箇条書きの項目間は段落間と同じ")

    for frame in [code, table, quote] {
      let frameEnding = listItem([paragraph, frame])
      XCTAssertEqual(
        listItemTopGaps(of: bulletList(isTight: true, [textItem, frameEnding, textItem])),
        [0, tightGap, paragraphGap],
        "密な箇条書きでは枠で終わる項目の後ろだけを段落間と同じに広げる")
    }

    let nestedFrameEnding = listItem([
      paragraph,
      .list(bulletList(isTight: true, [textItem, listItem([paragraph, code])])),
    ])
    XCTAssertEqual(
      listItemTopGaps(of: bulletList(isTight: true, [textItem, nestedFrameEnding, textItem])),
      [0, tightGap, paragraphGap],
      "入れ子箇条書きの末尾が枠で終わる項目は、手前は詰めたまま後ろを広げる")

    let itemParaGap = gap(after: paragraph, before: paragraph, inListItem: true)
    XCTAssertLessThan(gap(after: paragraph, before: list, inListItem: true), itemParaGap)
    XCTAssertLessThan(gap(after: paragraph, before: code, inListItem: true), itemParaGap)
    XCTAssertLessThan(itemParaGap, looseGap, "項目内の段落間は間を空けた項目間より狭い")
    XCTAssertEqual(
      gap(after: paragraph, before: heading3, inListItem: true),
      gap(after: paragraph, before: heading3, inListItem: false),
      "項目内の見出しは外と同じ規則に従う")
  }

  func testStreamPairsReflectBelongingBoundariesAndWarningSeparation() {
    let items = streamItems([
      human("最初の発話"),
      .message(text: "文で終わる回答"),
      .message(text: "続く回答"),
      .message(text: "枠で終わる回答\n\n```\nlet x = 1\n```"),
      workTool("t1"),
      workTool("t2"),
      modelLog(),
      .deadlock(waitingChildren: ["s2"]),
      workTool("t3"),
      .message(text: "行の後の回答"),
      completedOutcome(),
      modelLog(),
      handoffEntry(),
      human("境界線の直後の発話"),
      workTool("t4"),
      human("通常の発話"),
    ])

    let gaps = HarnessStreamSpacing.bottomGaps(of: items, textMetrics: .standard)
    let userToAnswer = gaps[items[0].id]!
    let answerToAnswer = gaps[items[1].id]!
    let frameAnswerToRow = gaps[items[3].id]!
    let workToNormalLog = gaps[items[4].id]!
    let normalLogToWarning = gaps[items[5].id]!
    let warningToWork = gaps[items[6].id]!
    let rowToAnswer = gaps[items[7].id]!
    let textAnswerToMeta = gaps[items[8].id]!
    let metaToLog = gaps[items[9].id]!
    let logToHandoff = gaps[items[10].id]!
    let handoffToUser = gaps[items[11].id]!
    let userToWork = gaps[items[12].id]!
    let workToUser = gaps[items[13].id]!
    let last = gaps[items[14].id]!

    XCTAssertEqual(last, 0, "末尾項目の下余白は 0")
    XCTAssertEqual(HarnessStreamSpacing.liveStatusTopGap(after: nil, textMetrics: .standard), 0)
    XCTAssertEqual(userToAnswer, userToWork, "発話の後ろは回答でも作業行でも同じだけ空ける")
    XCTAssertEqual(
      HarnessStreamSpacing.liveStatusTopGap(after: items[0], textMetrics: .standard), userToAnswer,
      "発話の直後の進行中行も回答と同じだけ空ける")

    XCTAssertLessThan(textAnswerToMeta, answerToAnswer, "完了メタ行は直前の回答の近くに置く")
    XCTAssertEqual(metaToLog, answerToAnswer, "完了メタ行の後ろは次の項目から離す")
    XCTAssertGreaterThan(frameAnswerToRow, textAnswerToMeta, "枠で終わる回答の後ろは枠補正を足す")
    XCTAssertLessThan(frameAnswerToRow, rowToAnswer)
    XCTAssertGreaterThan(rowToAnswer, textAnswerToMeta, "行の後ろの回答は回答直後の行より広く空ける")

    XCTAssertEqual(workToNormalLog, 0, "通常の作業行とログ行の間は外側の余白を持たない")
    XCTAssertGreaterThan(normalLogToWarning, 0, "背景色付きのログ行の前には隙間を空ける")
    XCTAssertEqual(normalLogToWarning, warningToWork, "背景色付きのログ行の後ろも同じだけ空ける")
    XCTAssertLessThan(normalLogToWarning, textAnswerToMeta)

    XCTAssertEqual(logToHandoff, answerToAnswer, "境界線の前は段落間と同じ")
    XCTAssertEqual(handoffToUser, logToHandoff, "境界線の直後は発話でも境界線の余白を使う")
    XCTAssertLessThan(handoffToUser, workToUser, "通常の発話の上は境界線直後より広い")

    assertFrameEndingAndLiveStatusStreamRules(
      textAnswerGap: textAnswerToMeta, frameAnswerGap: frameAnswerToRow,
      rowToAnswerGap: rowToAnswer, answerToAnswerGap: answerToAnswer)
  }

  func testStreamAndMarkdownGapsScaleProportionallyAcrossTextZoom() {
    let paragraph = block("段落")
    let heading = block("## 見出し")
    let item = listItem([paragraph])
    let list = HarnessMarkdownList(kind: .bullet, isTight: true, items: [item, item])
    let stream = streamItems([
      human("1 つ目"),
      .message(text: "回答"),
      workTool("t1"),
      modelLog(),
      .deadlock(waitingChildren: ["s2"]),
      human("2 つ目"),
    ])

    let baseMd = HarnessMarkdownSpacing.gap(
      after: paragraph, before: heading, inListItem: false, textMetrics: .standard)
    let baseList = HarnessMarkdownSpacing.listItemTopGaps(of: list, textMetrics: .standard)[1]
    let baseStream = HarnessStreamSpacing.bottomGaps(of: stream, textMetrics: .standard)
    let baseLive = HarnessStreamSpacing.liveStatusTopGap(
      after: stream[2], textMetrics: .standard)

    for percent in [80, 150, 200] {
      let scale = CGFloat(percent) / 100
      let metrics = HarnessTextMetrics(percent: percent)
      XCTAssertEqual(
        HarnessMarkdownSpacing.gap(
          after: paragraph, before: heading, inListItem: false, textMetrics: metrics),
        baseMd * scale, accuracy: 0.001, "\(percent)% Markdown")
      XCTAssertEqual(
        HarnessMarkdownSpacing.listItemTopGaps(of: list, textMetrics: metrics)[1],
        baseList * scale, accuracy: 0.001, "\(percent)% List")
      let scaledStream = HarnessStreamSpacing.bottomGaps(of: stream, textMetrics: metrics)
      for entry in stream {
        XCTAssertEqual(
          scaledStream[entry.id]!, baseStream[entry.id]! * scale, accuracy: 0.001,
          "\(percent)% \(entry.id)")
      }
      XCTAssertEqual(scaledStream[stream.last!.id], 0, "\(percent)% 末尾は 0 のまま")
      XCTAssertEqual(scaledStream[stream[2].id], 0, "\(percent)% 通常行どうしは 0 のまま")
      XCTAssertEqual(
        HarnessStreamSpacing.liveStatusTopGap(after: stream[2], textMetrics: metrics),
        baseLive * scale, accuracy: 0.001, "\(percent)% Live")
    }
  }

  private func assertFrameEndingAndLiveStatusStreamRules(
    textAnswerGap: CGFloat,
    frameAnswerGap: CGFloat,
    rowToAnswerGap: CGFloat,
    answerToAnswerGap: CGFloat
  ) {
    let nestedFrameAnswer = streamItems([
      .message(text: "- 親項目\n  - 子項目\n    ```\n    let a = 1\n    ```"),
      workTool("n1"),
    ])
    let frameThenTextAnswer = streamItems([
      .message(text: "```\nlet a = 1\n```\n\n終わりの文"),
      workTool("n2"),
    ])
    let nestedGaps = HarnessStreamSpacing.bottomGaps(of: nestedFrameAnswer, textMetrics: .standard)
    let textTailGaps = HarnessStreamSpacing.bottomGaps(
      of: frameThenTextAnswer, textMetrics: .standard)
    XCTAssertEqual(nestedGaps[nestedFrameAnswer[0].id], frameAnswerGap, "入れ子箇条書き末尾の枠も枠補正する")
    XCTAssertEqual(textTailGaps[frameThenTextAnswer[0].id], textAnswerGap, "末尾が文なら枠補正しない")

    let liveAfterRow = HarnessStreamSpacing.liveStatusTopGap(
      after: nestedFrameAnswer[1], textMetrics: .standard)
    let liveAfterText = HarnessStreamSpacing.liveStatusTopGap(
      after: frameThenTextAnswer[0], textMetrics: .standard)
    let liveAfterFrame = HarnessStreamSpacing.liveStatusTopGap(
      after: nestedFrameAnswer[0], textMetrics: .standard)
    XCTAssertGreaterThan(liveAfterRow, 0, "完了した行の後ろの進行中行は間隔を空けて見分けられる")
    XCTAssertLessThan(liveAfterRow, rowToAnswerGap)
    XCTAssertEqual(liveAfterText, textAnswerGap)
    XCTAssertEqual(liveAfterFrame, frameAnswerGap)

    let metaTail = streamItems([.message(text: "回答"), completedOutcome()])
    XCTAssertEqual(
      HarnessStreamSpacing.liveStatusTopGap(after: metaTail[1], textMetrics: .standard),
      answerToAnswerGap, "完了メタ行の後ろの進行中行は段落間と同じ")
  }

  func block(_ markdown: String) -> HarnessMarkdownBlock {
    HarnessMarkdown.blocks(markdown)[0]
  }

  func listItem(_ blocks: [HarnessMarkdownBlock]) -> HarnessMarkdownListItem {
    HarnessMarkdownListItem(task: nil, blocks: blocks)
  }

  func bulletList(
    isTight: Bool, _ items: [HarnessMarkdownListItem]
  ) -> HarnessMarkdownList {
    HarnessMarkdownList(kind: .bullet, isTight: isTight, items: items)
  }

  func gap(
    after previous: HarnessMarkdownBlock,
    before next: HarnessMarkdownBlock,
    inListItem: Bool = false
  ) -> CGFloat {
    HarnessMarkdownSpacing.gap(
      after: previous, before: next, inListItem: inListItem, textMetrics: .standard)
  }

  func listItemTopGaps(of list: HarnessMarkdownList) -> [CGFloat] {
    HarnessMarkdownSpacing.listItemTopGaps(of: list, textMetrics: .standard)
  }

  func streamItems(_ entries: [HarnessEntry]) -> [HarnessStreamItem] {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": entries])
    return model.displayedItems
  }

  func human(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  func workTool(_ id: String, output: String = "ok") -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: id, title: "run \(id)", kind: "execute", status: .completed, content: [],
        output: output))
  }

  func modelLog() -> HarnessEntry {
    .model(
      HarnessModelEntry(
        result: .switched, requested: "claude-opus-4-6", current: "claude-opus-4-6",
        options: [], error: nil))
  }

  func completedOutcome() -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 12_000)))
  }

  func handoffEntry() -> HarnessEntry {
    .parentHandoff(
      HarnessParentHandoffEntry(
        fromKind: .claude, fromModel: "claude-opus-4-6", toKind: .codex, toModel: "gpt-5.4",
        recentTurnCount: 1, changedFiles: [], totalChangedFileCount: 0,
        resumableChildren: [], totalResumableChildCount: 0))
  }
}
