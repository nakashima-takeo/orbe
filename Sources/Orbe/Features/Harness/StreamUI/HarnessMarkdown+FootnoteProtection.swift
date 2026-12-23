import Foundation

/// ハーネスの Markdown 変換が、共通の脚注の前処理（`MarkdownFootnotes`）を使う口。
extension HarnessMarkdown {
  typealias SourceIndex = MarkdownFootnotes.SourceIndex

  static func escapeFootnoteDefinitions(in source: String, document: Node) -> String? {
    MarkdownFootnotes.escapeDefinitions(in: source, document: document)
  }

  static func consumeListMarker(in bytes: ArraySlice<UInt8>, from start: Int) -> Int? {
    MarkdownFootnotes.consumeListMarker(in: bytes, from: start)
  }

  static func parseTaskListMarker(
    in bytes: ArraySlice<UInt8>, from start: Int
  ) -> (state: HarnessMarkdownTaskState, nextOffset: Int)? {
    MarkdownFootnotes.parseTaskListMarker(in: bytes, from: start).map {
      (state: $0.isChecked ? .checked : .unchecked, nextOffset: $0.nextOffset)
    }
  }
}
