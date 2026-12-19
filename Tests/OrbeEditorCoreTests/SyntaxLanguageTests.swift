import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 拡張子・ファイル名からの言語の決定と、16 文法すべての queries が `.build` の資源バンドルから解けること。
final class SyntaxLanguageTests: XCTestCase {
  func testDetectByExtensionAndName() {
    func lang(_ name: String) -> SyntaxLanguage? {
      SyntaxLanguage.detect(url: URL(fileURLWithPath: "/x/\(name)"))
    }
    XCTAssertEqual(lang("a.JSON"), .json, "拡張子は大文字小文字を区別しない")
    XCTAssertEqual(lang("Dockerfile"), .dockerfile)
    XCTAssertEqual(lang("Dockerfile.dev"), .dockerfile)
    XCTAssertNil(lang("LICENSE"))
    XCTAssertNil(lang("a.txt"))
  }

  /// 16 文法の queries（highlights・injections）が全部読めて Query に組める。
  func testEveryGrammarResolvesFromBuildProducts() {
    let registry = LanguageRegistry(queriesRoot: Queries.root)
    for grammar in Grammar.allCases {
      let rules = registry.rules(for: grammar)
      XCTAssertNotNil(rules, "\(grammar) の queries が解けない（\(Queries.root.path)）")
      if grammar.injectionFile != nil {
        XCTAssertNotNil(rules?.injections, "\(grammar) に injections が無い")
      }
    }
    XCTAssertNotNil(registry.rules(forInjection: "markdown_inline"))
    XCTAssertNotNil(registry.rules(forInjection: "ts"))
    XCTAssertNil(registry.rules(forInjection: "regex"), "持たない言語は nil（injection は無視される）")
  }

  func testMissingRootMeansNoColors() {
    XCTAssertNil(LanguageRegistry(queriesRoot: nil).rules(for: SyntaxLanguage.swift))
    let empty = TestScratch.caseDir.appendingPathComponent("orbe-no-queries")
    XCTAssertNil(LanguageRegistry(queriesRoot: empty).rules(for: SyntaxLanguage.swift))
  }

  /// 単発ハイライト（同期・非同期）が fenced code の新規エイリアス・複数トークン `infoString`・
  /// マルチバイト／絵文字後の UTF-16 座標・`maxBytes` 厳密境界・フォールバック（空／未知言語／root 不在）を守る。
  func testOneshotHighlightResolvesFencedAliasesUTF16AndSizeLimits() async {
    let registry = LanguageRegistry(queriesRoot: Queries.root)

    // 新規追加エイリアス（mts / cts / mjs / cjs / htm）が正規言語と同じ構文彩色へ解決される。
    struct AliasSample {
      let alias: String
      let canonical: String
      let code: String
    }
    let aliasSamples: [AliasSample] = [
      AliasSample(alias: "mts", canonical: "ts", code: "export const x: number = 1"),
      AliasSample(alias: "cts", canonical: "ts", code: "export const x: number = 1"),
      AliasSample(alias: "mjs", canonical: "js", code: "function f() { return 1 }"),
      AliasSample(alias: "cjs", canonical: "js", code: "function f() { return 1 }"),
      AliasSample(alias: "htm", canonical: "html", code: "<div class=\"a\">ok</div>"),
    ]
    for sample in aliasSamples {
      let expected = registry.highlightSync(code: sample.code, language: sample.canonical)
      XCTAssertFalse(expected.isEmpty, "前提: \(sample.canonical) は非空スパンを返す")
      let syncSpans = registry.highlightSync(code: sample.code, language: sample.alias)
      XCTAssertEqual(syncSpans, expected, "\(sample.alias) は \(sample.canonical) と同一の同期結果を返す")
      let asyncSpans = await registry.highlight(code: sample.code, language: sample.alias)
      XCTAssertEqual(asyncSpans, expected, "\(sample.alias) の非同期結果が同期結果と一致する")
    }

    // 複数トークン・大文字小文字 infoString と絵文字（サロゲートペア）・日本語後の UTF-16 座標整合。
    let multiByteCode = "let 絵文字 = \"🚀日本語\"\nfunc run() { _ = 絵文字 }"
    let utf16 = multiByteCode as NSString
    let spans = await registry.highlight(code: multiByteCode, language: "Swift title=main.swift")
    XCTAssertFalse(spans.isEmpty)
    for span in spans {
      XCTAssertLessThanOrEqual(NSMaxRange(span.range), utf16.length)
    }
    XCTAssertTrue(
      spans.contains { $0.role == .keyword && utf16.substring(with: $0.range) == "let" })
    XCTAssertTrue(
      spans.contains { $0.role == .keyword && utf16.substring(with: $0.range) == "func" },
      "サロゲートペア後のキーワード座標が UTF-16 単位で一致する")
    XCTAssertTrue(
      spans.contains { $0.role == .function && utf16.substring(with: $0.range) == "run" },
      "サロゲートペア後の関数名座標が UTF-16 単位で一致する")
    XCTAssertTrue(
      spans.contains { $0.role == .string && utf16.substring(with: $0.range).contains("🚀日本語") })

    // maxBytes の厳密境界（ちょうど上限は彩色、+1 で空）およびフォールバック。
    let boundaryCode = "let x = 1"  // 9 bytes
    XCTAssertFalse(
      registry.highlightSync(code: boundaryCode, language: "swift", maxBytes: 9).isEmpty)
    XCTAssertTrue(
      registry.highlightSync(code: boundaryCode, language: "swift", maxBytes: 8).isEmpty)
    let asyncAtLimit = await registry.highlight(code: boundaryCode, language: "swift", maxBytes: 9)
    let asyncOverLimit = await registry.highlight(
      code: boundaryCode, language: "swift", maxBytes: 8)
    XCTAssertFalse(asyncAtLimit.isEmpty)
    XCTAssertTrue(asyncOverLimit.isEmpty)

    XCTAssertTrue(registry.highlightSync(code: "", language: "swift").isEmpty)
    XCTAssertTrue(registry.highlightSync(code: boundaryCode, language: "   ").isEmpty)
    XCTAssertTrue(registry.highlightSync(code: boundaryCode, language: "unknownlang").isEmpty)
    XCTAssertTrue(
      LanguageRegistry(queriesRoot: nil).highlightSync(code: boundaryCode, language: "swift")
        .isEmpty)
  }

  /// 単発非同期ハイライトは事前キャンセルおよび解析中のキャンセルのいずれでも中断し空配列を返す。
  func testOneshotHighlightStopsWhenTaskIsCancelled() async {
    let registry = LanguageRegistry(queriesRoot: Queries.root)
    // 初回の文法ロード時間を取り除き、解析本体のキャンセルを確実に踏ませる。
    XCTAssertFalse(registry.highlightSync(code: "let x = 1", language: "swift").isEmpty)

    // 事前キャンセル済みタスクは解析せずに空を返す。
    let preCancelled = Task { () -> [HighlightSpan] in
      withUnsafeCurrentTask { $0?.cancel() }
      return await registry.highlight(code: "let x = 1", language: "swift")
    }
    let preResult = await preCancelled.value
    XCTAssertTrue(preResult.isEmpty, "事前キャンセル済みタスクは空配列を返す")

    // 大規模 Swift 解析を起動して協調スレッドへ譲り、キュー投入・解析中にキャンセルする。
    let largeSwift = String(repeating: "let a = f(b, c) + 1 // note\n", count: 40_000)
    for round in 1...3 {
      let (entered, continuation) = AsyncStream<Void>.makeStream()
      let task = Task { () -> [HighlightSpan] in
        continuation.yield()
        continuation.finish()
        return await registry.highlight(code: largeSwift, language: "swift", maxBytes: 2_000_000)
      }
      var iterator = entered.makeAsyncIterator()
      _ = await iterator.next()
      for _ in 0..<8 { await Task.yield() }
      task.cancel()
      let spans = await task.value
      XCTAssertTrue(spans.isEmpty, "\(round) 回目: 解析中キャンセルで空配列を返す")
    }
  }
}
