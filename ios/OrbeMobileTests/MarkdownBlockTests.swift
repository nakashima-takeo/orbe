import Foundation
import Testing

@testable import OrbeMobile

struct MarkdownBlockTests {
  func words(_ blocks: [MarkdownBlock]) -> [String] {
    blocks.flatMap { String($0.text.characters).split(separator: /\s+/).map(String.init) }
  }

  @Test("Markdown を、見出し・段落・箇条書き・コードに分ける") func separatesBlocks() {
    let blocks = MarkdownBlock.parse(
      """
      # 自動再接続

      切れたら**つなぎ直す**。

      3. 検知する

         間隔は 1 秒から。
      4. 受け取り直す
         - 一覧

      ```
      let a = 1

      let b = 2
      ```
      """)
    #expect(
      blocks.map(\.kind) == [
        .heading(level: 1), .paragraph, .item(.number(3), depth: 1), .item(nil, depth: 1),
        .item(.number(4), depth: 1), .item(.bullet, depth: 2), .code,
      ])
    #expect(
      blocks.map { String($0.text.characters) } == [
        "自動再接続", "切れたらつなぎ直す。", "検知する", "間隔は 1 秒から。", "受け取り直す", "一覧",
        "let a = 1\n\nlet b = 2",
      ])
  }

  @Test(
    "表・引用・リンクは文字を残し、日本語の文の途中の改行は詰める",
    arguments: [
      ("| 引数 | 説明 |\n| --- | --- |\n| kind | 種類 |", ["引数", "説明", "kind", "種類"]),
      ("> 引用した文", ["引用した文"]),
      ("[手順](https://example.com)を読む", ["手順を読む"]),
      ("一覧が\n更新されない", ["一覧が更新されない"]),
      ("retry\ninterval", ["retry", "interval"]),
    ])
  func keepsText(source: String, expected: [String]) {
    let blocks = MarkdownBlock.parse(source)
    #expect(words(blocks) == expected)
    #expect(
      blocks.allSatisfy { $0.kind == .paragraph && $0.text.runs.allSatisfy { $0.link == nil } })
  }
}
