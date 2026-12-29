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
      XCTAssertEqual(gap(after: heading2, before: frame), gap(after: heading2, before: paragraph))
    }

    for neighbor in [paragraph, heading2, code] {
      XCTAssertEqual(gap(after: neighbor, before: rule), paragraphGap, "水平線の前は相手を問わず段落間と同じ")
      XCTAssertEqual(gap(after: rule, before: neighbor), paragraphGap, "水平線の後ろは相手を問わず段落間と同じ")
    }
    XCTAssertEqual(
      gap(after: rule, before: paragraph, inListItem: true), paragraphGap,
      "箇条書きの項目内の水平線も外と同じ切れ目を保つ")
  }

  func testMarkdownListSpacingSeparatesFrameItemsAndNestsTighterInsideItems() {
    let paragraph = block("項目内の段落")
    let list = block("- 入れ子")
    let code = block("```\nlet x = 1\n```")
    let table = block("| A |\n| --- |\n| 1 |")
    let quote = block("> 引用")
    let heading3 = block("### 見出し")

    let paragraphGap = gap(after: paragraph, before: paragraph)
    let textItem = listItem([paragraph])
    let tightGap = listItemGaps(of: bulletList(isTight: true, [textItem, textItem]))[0]
    let looseGap = listItemGaps(of: bulletList(isTight: false, [textItem, textItem]))[0]
    XCTAssertLessThan(tightGap, paragraphGap, "詰めた箇条書きの項目間は段落間より狭い")
    XCTAssertEqual(looseGap, paragraphGap, "間を空けた箇条書きの項目間は段落間と同じ")

    for frame in [code, table, quote] {
      let frameItem = listItem([paragraph, frame])
      XCTAssertEqual(
        listItemGaps(
          of: bulletList(isTight: true, [textItem, textItem, frameItem, textItem, textItem])),
        [tightGap, paragraphGap, paragraphGap, tightGap],
        "詰めた箇条書きでは枠を含む項目の前後だけを段落間と同じに広げる")
    }

    let nestedFrameItem = listItem([
      paragraph,
      .list(bulletList(isTight: true, [textItem, listItem([paragraph, code])])),
    ])
    XCTAssertEqual(
      listItemGaps(of: bulletList(isTight: true, [textItem, nestedFrameItem, textItem])),
      [paragraphGap, paragraphGap],
      "入れ子の箇条書きに枠を含む項目も前後を広げる")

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
    let answerToMeta = gaps[items[8].id]!
    let metaToLog = gaps[items[9].id]!
    let logToHandoff = gaps[items[10].id]!
    let handoffToUser = gaps[items[11].id]!
    let userToWork = gaps[items[12].id]!
    let workToUser = gaps[items[13].id]!

    XCTAssertNil(gaps[items[14].id], "末尾の項目の後ろには区切りを付けない")
    XCTAssertEqual(HarnessStreamSpacing.liveStatusTopGap(after: nil, textMetrics: .standard), 0)
    XCTAssertEqual(userToAnswer, userToWork, "発話の後ろは回答でも作業行でも同じだけ空ける")
    XCTAssertEqual(
      HarnessStreamSpacing.liveStatusTopGap(after: items[0], textMetrics: .standard), userToAnswer,
      "発話の直後の進行中行も回答と同じだけ空ける")

    XCTAssertLessThan(answerToMeta, answerToAnswer, "完了メタ行は直前の回答の近くに置く")
    XCTAssertEqual(metaToLog, answerToAnswer, "完了メタ行の後ろは次の項目から離す")
    XCTAssertEqual(frameAnswerToRow, answerToMeta, "回答の直後の行は回答の終わり方を問わず同じだけ空ける")
    XCTAssertGreaterThan(rowToAnswer, answerToMeta, "行の後ろの回答は回答直後の行より広く空ける")

    XCTAssertEqual(workToNormalLog, 0, "通常の作業行とログ行の間は外側の余白を持たない")
    XCTAssertGreaterThan(normalLogToWarning, 0, "背景色付きのログ行の前には隙間を空ける")
    XCTAssertEqual(normalLogToWarning, warningToWork, "背景色付きのログ行の後ろも同じだけ空ける")
    XCTAssertLessThan(normalLogToWarning, answerToMeta)

    XCTAssertEqual(logToHandoff, answerToAnswer, "境界線の前は段落間と同じ")
    XCTAssertEqual(handoffToUser, logToHandoff, "境界線の直後は発話でも境界線の余白を使う")
    XCTAssertLessThan(handoffToUser, workToUser, "通常の発話の上は境界線直後より広い")

    let liveAfterRow = HarnessStreamSpacing.liveStatusTopGap(
      after: items[4], textMetrics: .standard)
    XCTAssertGreaterThan(liveAfterRow, 0, "完了した行の後ろの進行中行は間隔を空けて見分けられる")
    XCTAssertLessThan(liveAfterRow, rowToAnswer)
    XCTAssertEqual(
      HarnessStreamSpacing.liveStatusTopGap(after: items[1], textMetrics: .standard), answerToMeta,
      "回答の後ろの進行中行は完了メタ行と同じだけ空ける")
    XCTAssertEqual(
      HarnessStreamSpacing.liveStatusTopGap(after: items[9], textMetrics: .standard),
      answerToAnswer, "完了メタ行の後ろの進行中行は段落間と同じ")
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
    let baseList = listItemGaps(of: list)[0]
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
        listItemGaps(of: list, textMetrics: metrics)[0],
        baseList * scale, accuracy: 0.001, "\(percent)% List")
      let scaledStream = HarnessStreamSpacing.bottomGaps(of: stream, textMetrics: metrics)
      for entry in stream.dropLast() {
        XCTAssertEqual(
          scaledStream[entry.id]!, baseStream[entry.id]! * scale, accuracy: 0.001,
          "\(percent)% \(entry.id)")
      }
      XCTAssertEqual(scaledStream[stream[2].id], 0, "\(percent)% 通常行どうしは 0 のまま")
      XCTAssertEqual(
        HarnessStreamSpacing.liveStatusTopGap(after: stream[2], textMetrics: metrics),
        baseLive * scale, accuracy: 0.001, "\(percent)% Live")
    }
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

  func listItemGaps(
    of list: HarnessMarkdownList, textMetrics: HarnessTextMetrics = .standard
  ) -> [CGFloat] {
    zip(list.items, list.items.dropFirst()).map { previous, next in
      HarnessMarkdownSpacing.listItemGap(
        after: previous, before: next, isTight: list.isTight, textMetrics: textMetrics)
    }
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
