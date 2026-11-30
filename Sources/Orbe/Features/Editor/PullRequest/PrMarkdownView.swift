import OrbeEditorCore
import SwiftUI

/// PR の概要の説明を段の列にしたもの。変換は本文の長さに比例するので、main の外で行う。
@MainActor @Observable
final class PrDescription {
  private var converted: (source: String, blocks: [PrCommentBlock])?

  /// 説明の本文 `source` の段の列（変換し終えていなければ nil）。
  func blocks(of source: String) -> [PrCommentBlock]? {
    converted.flatMap { $0.source == source ? $0.blocks : nil }
  }

  /// 説明の本文 `source` を、まだ変換していなければ裏で段の列に変換する。
  func convert(_ source: String) async {
    guard blocks(of: source) == nil else { return }
    let blocks = await Task.detached(priority: .userInitiated) {
      PrCommentMarkdown.blocks(source)
    }.value
    guard !Task.isCancelled else { return }
    converted = (source, blocks)
  }
}

/// GitHub の Markdown の本文を、コメントの本文と同じ変換（`PrCommentMarkdown`）の段の列 `blocks` で描く SwiftUI の部品（PR の
/// 概要の説明）。段の字の見え方（字体・色・インラインコードの地・リンク・取り消し線）は段が持つ値をそのまま使い、段の間・字の行の
/// 高さ・コードブロックの地・引用の線・箇条書きの印は、コメントの本文と同じトークンで置く。提案の段は、コードブロックと同じく
/// 置く（提案はレビューのコメントだけの物）。インラインコードの地は字の地で描く（コメントの本文の左右の余白と角丸は持たない）。
/// 本文は選んでコピーでき、リンクは押すとブラウザで開く。
struct PrMarkdownView: View {
  let blocks: [PrCommentBlock]

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Layout.editorPrBodyBlockGap) {
      ForEach(blocks.indices, id: \.self) { index in
        PrMarkdownBlockView(
          block: blocks[index],
          joining: index + 1 < blocks.count ? blocks[index + 1].quoteBars : [])
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 段 1 つ。字の段は字下げの位置から、コードの段は字下げの位置からの地（角丸 4・余白 8）の中に字を置く。箇条書きの印は段の
/// 1 行目に、引用の線は段の高さいっぱいに（次の段が同じ引用なら段の間も）引く。
private struct PrMarkdownBlockView: View {
  let block: PrCommentBlock
  let joining: [PrCommentBlock.QuoteBar]

  private static let quoteAlpha = 0.12
  private static let codeGroundAlpha = 0.35

  private var isCode: Bool { block.kind != .text }

  var body: some View {
    let pad = isCode ? Theme.Layout.editorPrBodyCodePad : 0
    let font = Theme.Typography.editorPrThreadBody
    Text(Self.attributed(block))
      .lineSpacing(font.extraLeading(lineHeight: Theme.Typography.editorPrThreadBodyLineHeight))
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
      .padding(pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        if isCode {
          RoundedRectangle(cornerRadius: Theme.Layout.editorPrBodyCodeRadius)
            .fill(Color(nsColor: EditorStyle.sunk(Self.codeGroundAlpha)))
        }
      }
      .padding(.leading, block.indent)
      .overlay(alignment: .topLeading) {
        ForEach(block.markers.indices, id: \.self) { index in
          let marker = block.markers[index]
          Text(marker.text)
            .font(Font(font as CTFont))
            .foregroundStyle(Color.theme.textMuted)
            .offset(x: marker.x, y: pad)
        }
      }
      .background(alignment: .topLeading) {
        GeometryReader { geometry in
          ForEach(block.quoteBars.indices, id: \.self) { index in
            let bar = block.quoteBars[index]
            Rectangle()
              .fill(Color(nsColor: EditorStyle.hairline(Self.quoteAlpha)))
              .frame(
                width: Theme.Layout.editorPrBodyQuoteBar,
                height: geometry.size.height
                  + (joining.contains(bar) ? Theme.Layout.editorPrBodyBlockGap : 0)
              )
              .offset(x: bar.x)
          }
        }
      }
  }

  /// 段の字を、見え方ごとの字体・色・インラインコードの地・取り消し線・リンクの付いた文にする。
  private static func attributed(_ block: PrCommentBlock) -> AttributedString {
    var result = AttributedString()
    let units = block.text.string.utf16
    var start = units.startIndex
    for (index, style) in block.text.styles.enumerated() {
      let end =
        units.index(start, offsetBy: style.length, limitedBy: units.endIndex) ?? units.endIndex
      var run = AttributedString(String(units[start..<end]) ?? "")
      run.font = Font(style.font)
      run.foregroundColor = Color(nsColor: style.color)
      if style.leadingPadding > 0 {
        run.backgroundColor = Color(nsColor: Theme.Color.editorPrInlineCode)
      }
      if block.strikes.contains(index) { run.strikethroughStyle = .single }
      if let link = block.links[index] { run.link = link }
      result += run
      start = end
    }
    return result
  }
}
