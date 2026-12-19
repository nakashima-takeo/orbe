import Foundation
import XCTest

@testable import Orbe

/// `HarnessMarkdown` の 2 パス AST 脚注定義保護（#1）および生 UTF-8 ベースの
/// `HarnessDiffCacheKey` 非衝突（#2: `Equatable`/`Hashable`/`committedDiffCache`/`permissionDiffCache`）を守る。
extension HarnessDiffAndMarkdownTests {
  /// 2 パス AST 脚注保護が引用過消費フェンス・タブ付き引用フェンス・HTML ブロック・先頭 `|` 省略表・
  /// 複数行インラインコード／HTML スパンへ `\` を混入せず、リスト未閉鎖フェンス脱出・タブ区切り・
  /// 4 スペース継続段落の脚注定義を消失させないことを守る。
  func testHarnessStreamTwoPassASTFootnoteProtectionBoundaries() {
    assertQuoteOverconsumptionAndTabFenceDoNotCorrupt()
    assertHTMLBlocksAndPipeOmittedTablesDoNotGetBackslash()
    assertMultilineInlineCodeAndHTMLSpanDoNotGetBackslash()
    assertListDedentedFenceTabContainersAndFourSpaceContinuationPreserveFootnotes()
  }

  /// `HarnessDiffCacheKey` が NFC/NFD 正準等価ペアや `nil`/`""` を生 UTF-8 バイトで区別し、
  /// `committedDiffCache` と `permissionDiffCache` の双方で衝突・改変隠蔽を起こさないことを守る。
  func testDiffCacheKeyUTF8EqualityAndCachesDoNotCollideOnNfcNfd() throws {
    let nfc = "\u{304C}\n"  // が (NFC)
    let nfd = "\u{304B}\u{3099}\n"  // か + 濁点 (NFD)
    XCTAssertEqual(nfc, nfd, "前提: Swift の String == では NFC と NFD が等価")

    let kNfcNfc = HarnessDiffCacheKey(oldText: nfc, newText: nfc)
    let kNfcNfd = HarnessDiffCacheKey(oldText: nfc, newText: nfd)
    let kNfdNfc = HarnessDiffCacheKey(oldText: nfd, newText: nfc)
    let kNilNfc = HarnessDiffCacheKey(oldText: nil, newText: nfc)
    let kEmptyNfc = HarnessDiffCacheKey(oldText: "", newText: nfc)
    let distinctKeys = [kNfcNfc, kNfcNfd, kNfdNfc, kNilNfc, kEmptyNfc]

    for i in distinctKeys.indices {
      for j in distinctKeys.indices where i != j {
        XCTAssertNotEqual(distinctKeys[i], distinctKeys[j], "キー \(i) と \(j) が衝突しない")
      }
    }
    XCTAssertEqual(Set(distinctKeys).count, 5, "5 種のキーが Hashable 衝突なくすべて独立格納される")

    // 非連続 UTF-8 表現（NSString ブリッジ）でも同一 UTF-8 バイト列なら等価・同ハッシュになる。
    let bridgedNfc = NSString(string: nfc) as String
    let bridgedKey = HarnessDiffCacheKey(oldText: bridgedNfc, newText: bridgedNfc)
    XCTAssertEqual(bridgedKey, kNfcNfc)
    XCTAssertEqual(Set([kNfcNfc, bridgedKey]).count, 1)

    try assertCommittedDiffCacheDoesNotCollideOnNfcNfd(nfc: nfc, nfd: nfd)
    assertPermissionDiffCacheDoesNotCollideOnNfcNfd(nfc: nfc, nfd: nfd)
  }

  // MARK: - Markdown 2-Pass AST Protection Helpers

  private func assertQuoteOverconsumptionAndTabFenceDoNotCorrupt() {
    let source = """
      ```
      > ```
      [^1]: inside-top-fence
      ```

      [^2]: after-top-fence

      > ```
      > > ```
      > [^3]: inside-quoted-fence
      > ```
      >
      > [^4]: after-quoted-fence

      >\t```
      > [^5]: inside-tab-quoted-fence
      > ```
      """
    let blocks = HarnessMarkdown.blocks(source)
    let codes = collectCodeBlocks(in: blocks)
    let texts = collectParagraphTexts(in: blocks)
    XCTAssertEqual(
      codes,
      [
        "> ```\n[^1]: inside-top-fence",
        "> ```\n[^3]: inside-quoted-fence",
        "[^5]: inside-tab-quoted-fence",
      ],
      "トップレベル内 > ```・引用内 > > ```・引用直後タブ付きフェンスで誤終了や \\ 混入を起こさない")
    XCTAssertTrue(
      texts.contains("[^2]: after-top-fence"), "トップレベルフェンス閉鎖後の脚注定義が消失しない")
    XCTAssertTrue(
      texts.contains("[^4]: after-quoted-fence"), "引用内フェンス閉鎖後の脚注定義が消失しない")
  }

  private func assertHTMLBlocksAndPipeOmittedTablesDoNotGetBackslash() {
    let htmlSource = """
      <details>
      [^1]: inside-details
      </details>

      <pre>
      [^2]: inside-pre
      </pre>

      <pre>
      [^3]: two-line-pre</pre>

      [^4]: after-two-line-pre
      """
    let htmlTexts = collectParagraphTexts(in: HarnessMarkdown.blocks(htmlSource))
    XCTAssertTrue(
      htmlTexts.contains { $0.contains("[^1]: inside-details") && !$0.contains("\\[^1]") },
      "<details> HTML ブロック内に \\ を混入しない")
    XCTAssertTrue(
      htmlTexts.contains { $0.contains("[^2]: inside-pre") && !$0.contains("\\[^2]") },
      "<pre> HTML ブロック内に \\ を混入しない")
    XCTAssertTrue(
      htmlTexts.contains { $0.contains("[^3]: two-line-pre</pre>") && !$0.contains("\\[^3]") },
      "2 行 <pre> HTML ブロック終端行に \\ を混入しない")
    XCTAssertTrue(
      htmlTexts.contains("[^4]: after-two-line-pre"),
      "2 行 <pre> 直後の通常段落の脚注定義は保護されて消失しない")

    // 先頭 | 省略の GFM 表（単独・段落直後の両方）。段落 1 行目の脚注定義は表外として保護される。
    let tableSource = """
      colA | colB
      --- | ---
      [^1]: standalone-cell | val1

      [^2]: para-before-table
      colC | colD
      --- | ---
      [^3]: attached-cell | val2
      """
    let tableTexts = HarnessMarkdown.blocks(tableSource).map(\.plainText)
    XCTAssertTrue(
      tableTexts.contains { $0.contains("[^1]: standalone-cell") && !$0.contains("\\[^1]") },
      "単独の先頭 | 省略表へ \\ を混入しない")
    XCTAssertTrue(
      tableTexts.contains { $0.contains("[^3]: attached-cell") && !$0.contains("\\[^3]") },
      "段落直後の先頭 | 省略表へ \\ を混入しない")
    XCTAssertTrue(
      tableTexts.contains { $0.contains("[^2]: para-before-table") && !$0.contains("\\[^2]") },
      "表直前の段落行にある脚注定義は tableStartLine 補正で表外と判定され消失しない")
  }

  private func assertMultilineInlineCodeAndHTMLSpanDoNotGetBackslash() {
    let source = """
      prefix `foo
      [^1]: inside-inline-code` suffix

      prefix <span title="a
      [^2]: inside-html-inline">ok</span> suffix
      """
    let texts = collectParagraphTexts(in: HarnessMarkdown.blocks(source))
    XCTAssertTrue(
      texts.contains { $0.contains("[^1]: inside-inline-code") && !$0.contains("\\[^1]") },
      "複数行インラインコードスパンへ \\ を混入しない")
    XCTAssertTrue(
      texts.contains { $0.contains("[^2]: inside-html-inline") && !$0.contains("\\[^2]") },
      "複数行 HTML インラインスパンへ \\ を混入しない")
  }

  private func assertListDedentedFenceTabContainersAndFourSpaceContinuationPreserveFootnotes() {
    let source = """
      - ```
        code
      [^1]: after-list-unclosed

      >\t[^2]: tab-quote

      -\t[^3]: tab-bullet

      1.\t[^4]: tab-ordered

      10. item

          [^5]: four-space-continuation
      """
    let blocks = HarnessMarkdown.blocks(source)
    let codes = collectCodeBlocks(in: blocks)
    let texts = collectParagraphTexts(in: blocks)
    XCTAssertEqual(codes, ["code"], "リスト内未閉鎖フェンスのコード本体のみがコードブロックになる")
    XCTAssertTrue(
      texts.contains("[^1]: after-list-unclosed"),
      "リスト内未閉鎖フェンスのデデント脱出後の脚注定義は消失せず残る")
    XCTAssertTrue(texts.contains("[^2]: tab-quote"), "タブ区切り引用内の脚注定義を保護する")
    XCTAssertTrue(texts.contains("[^3]: tab-bullet"), "タブ区切り箇条書き内の脚注定義を保護する")
    XCTAssertTrue(texts.contains("[^4]: tab-ordered"), "タブ区切り番号付きリスト内の脚注定義を保護する")
    XCTAssertTrue(
      texts.contains("[^5]: four-space-continuation"),
      "4 スペース継続段落（10. item）の脚注定義を保護する")
  }

  // MARK: - Diff Cache Key Helpers

  private func assertCommittedDiffCacheDoesNotCollideOnNfcNfd(
    nfc: String,
    nfd: String
  ) throws {
    func tool(_ id: String, old: String?, new: String) -> HarnessEntry {
      .tool(
        HarnessToolEntry(
          id: id, title: "\(id).txt", kind: "edit", status: .completed,
          content: [.diff(path: "\(id).txt", oldText: old, newText: new)], output: ""))
    }
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: nil, state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "w", roleSource: .user,
        model: nil, state: .idle, isConnected: true),
    ]
    // s1 で (nfc, nfc) を先行キャッシュ (.empty) した後、s2 で 4 種の別ペアを投影しても衝突しない。
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: sessions,
      entriesBySession: [
        "s1": [tool("t0", old: nfc, new: nfc)],
        "s2": [
          tool("t1", old: nfc, new: nfd),
          tool("t2", old: nfd, new: nfc),
          tool("t3", old: nil, new: nfc),
          tool("t4", old: "", new: nfc),
        ],
      ])
    XCTAssertEqual(try extractDiffResult(from: model.displayedItems.flattenedLogs[0]), .empty)

    model.inspectSession("s2")
    let logs = model.displayedItems.flattenedLogs
    let nfcToNfd = try extractDiffResult(from: logs[0])
    let nfdToNfc = try extractDiffResult(from: logs[1])
    let nilToNfc = try extractDiffResult(from: logs[2])
    let emptyToNfc = try extractDiffResult(from: logs[3])

    assertNfcNfdDirection(nfcToNfd, expectedRemoved: "\u{304C}", expectedAdded: "\u{304B}\u{3099}")
    assertNfcNfdDirection(nfdToNfc, expectedRemoved: "\u{304B}\u{3099}", expectedAdded: "\u{304C}")
    XCTAssertEqual(nilToNfc.removedCount, 0)
    XCTAssertEqual(nilToNfc.addedCount, 1)
    XCTAssertEqual(emptyToNfc.removedCount, 0)
    XCTAssertEqual(emptyToNfc.addedCount, 1)
  }

  private func assertPermissionDiffCacheDoesNotCollideOnNfcNfd(nfc: String, nfd: String) {
    let dock = HarnessInquiryDockModel()
    XCTAssertEqual(dock.cachedDiff(oldText: nfc, newText: nfc), .empty)

    let nfcToNfd = dock.cachedDiff(oldText: nfc, newText: nfd)
    let nfdToNfc = dock.cachedDiff(oldText: nfd, newText: nfc)
    let nilToNfc = dock.cachedDiff(oldText: nil, newText: nfc)
    let emptyToNfc = dock.cachedDiff(oldText: "", newText: nfc)

    assertNfcNfdDirection(nfcToNfd, expectedRemoved: "\u{304C}", expectedAdded: "\u{304B}\u{3099}")
    assertNfcNfdDirection(nfdToNfc, expectedRemoved: "\u{304B}\u{3099}", expectedAdded: "\u{304C}")
    XCTAssertEqual(nilToNfc.removedCount, 0)
    XCTAssertEqual(nilToNfc.addedCount, 1)
    XCTAssertEqual(emptyToNfc.removedCount, 0)
    XCTAssertEqual(emptyToNfc.addedCount, 1)
  }

  private func assertNfcNfdDirection(
    _ result: HarnessDiffResult,
    expectedRemoved: String,
    expectedAdded: String
  ) {
    XCTAssertEqual(result.removedCount, 1)
    XCTAssertEqual(result.addedCount, 1)
    guard case .removed(_, let removedText)? = result.rows.first,
      case .added(_, let addedText)? = result.rows.dropFirst().first
    else {
      return XCTFail("removed / added 行が返っていない: \(result.rows)")
    }
    XCTAssertTrue(
      removedText.utf8.elementsEqual(expectedRemoved.utf8),
      "removed 側 UTF-8 が期待と一致する")
    XCTAssertTrue(
      addedText.utf8.elementsEqual(expectedAdded.utf8),
      "added 側 UTF-8 が期待と一致する")
  }

  private func extractDiffResult(from log: HarnessStreamLogItem) throws -> HarnessDiffResult {
    let result: HarnessDiffResult? =
      if case .diff(_, let diff, _)? = log.bodyBlocks.first { diff } else { nil }
    return try XCTUnwrap(result, "diff ブロックが取得できない: \(log)")
  }

  func collectCodeBlocks(in blocks: [HarnessMarkdownBlock]) -> [String] {
    var result: [String] = []
    for block in blocks {
      switch block {
      case .codeBlock(_, let code):
        result.append(code)
      case .blockQuote(let inner):
        result.append(contentsOf: collectCodeBlocks(in: inner))
      case .list(let list):
        for item in list.items {
          result.append(contentsOf: collectCodeBlocks(in: item.blocks))
        }
      case .heading, .paragraph, .table, .thematicBreak:
        break
      }
    }
    return result
  }

  func collectParagraphTexts(in blocks: [HarnessMarkdownBlock]) -> [String] {
    var result: [String] = []
    for block in blocks {
      switch block {
      case .paragraph(let runs):
        result.append(runs.plainText)
      case .blockQuote(let inner):
        result.append(contentsOf: collectParagraphTexts(in: inner))
      case .list(let list):
        for item in list.items {
          result.append(contentsOf: collectParagraphTexts(in: item.blocks))
        }
      case .heading, .codeBlock, .table, .thematicBreak:
        break
      }
    }
    return result
  }
}
