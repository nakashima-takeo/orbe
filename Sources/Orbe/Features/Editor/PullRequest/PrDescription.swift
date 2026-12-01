import Foundation

/// PR の概要の説明を段の列にしたもの（PR ごと）。変換は本文の長さに比例するので、main の外で行う。
@MainActor @Observable
final class PrDescription {
  private var converted: (source: String, blocks: [PrCommentBlock])?

  /// 最後に変換し終えた説明の段の列（まだ無ければ nil）。説明が書き換わっても、新しい本文を変換し終えるまでは前の本文の
  /// 段の列のまま。
  var blocks: [PrCommentBlock]? { converted?.blocks }

  /// 説明の本文 `source` を変換し終えている。
  func isConverted(_ source: String) -> Bool { converted?.source == source }

  /// 説明の本文 `source` が空——字が無いか、変換し終えて段が 1 つも無い（HTML のコメントと空白だけ）。
  func isEmpty(_ source: String) -> Bool {
    source.isEmpty || (isConverted(source) && converted?.blocks.isEmpty == true)
  }

  /// 説明の本文 `source` を、まだ変換していなければ裏で段の列に変換する。
  func convert(_ source: String) async {
    guard !isConverted(source) else { return }
    let blocks = await Task.detached(priority: .userInitiated) {
      PrCommentMarkdown.blocks(source)
    }.value
    guard !Task.isCancelled else { return }
    converted = (source, blocks)
  }
}
