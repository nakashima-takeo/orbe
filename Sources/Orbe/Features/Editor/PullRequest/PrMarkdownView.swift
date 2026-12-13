import OrbeEditorCore
import SwiftUI

/// GitHub の Markdown の本文を、コメントの本文と同じ変換（`PrCommentMarkdown`）の段の列 `blocks` で描く SwiftUI の部品。
/// 段の字の見え方（字体・色・インラインコードの地・リンク・取り消し線）は段が持つ値をそのまま使い、段の間・字の行の高さ・
/// コードブロックの地・引用の線・箇条書きの印は `Style` で差し替える（既定 `.prComment` は PR の概要と完全一致）。
/// 本文は選んでコピーでき、リンクは押すとブラウザで開く。
struct PrMarkdownView: View {
  /// 描画層の見た目定義。
  struct Style {
    let bodyFont: NSFont
    let bodyLineHeight: CGFloat
    let blockGap: CGFloat
    let codePadding: CGFloat
    let codeCornerRadius: CGFloat
    let codeBackground: Color
    let inlineCodeBackground: Color
    let markerColor: Color
    let quoteBarColor: Color
    let quoteBarWidth: CGFloat

    private static let quoteAlpha = 0.12
    private static let codeGroundAlpha = 0.35

    static var prComment: Style {
      Style(
        bodyFont: Theme.Typography.editorPrThreadBody,
        bodyLineHeight: Theme.Typography.editorPrThreadBodyLineHeight,
        blockGap: Theme.Layout.editorPrBodyBlockGap,
        codePadding: Theme.Layout.editorPrBodyCodePad,
        codeCornerRadius: Theme.Layout.editorPrBodyCodeRadius,
        codeBackground: Color(nsColor: EditorStyle.sunk(codeGroundAlpha)),
        inlineCodeBackground: Color(nsColor: Theme.Color.editorPrInlineCode),
        markerColor: Color.theme.editorMuted,
        quoteBarColor: Color(nsColor: EditorStyle.hairline(quoteAlpha)),
        quoteBarWidth: Theme.Layout.editorPrBodyQuoteBar
      )
    }
  }

  let blocks: [PrCommentBlock]
  var style: Style = .prComment

  var body: some View {
    VStack(alignment: .leading, spacing: style.blockGap) {
      ForEach(blocks.indices, id: \.self) { index in
        PrMarkdownBlockView(
          block: blocks[index],
          joining: index + 1 < blocks.count ? blocks[index + 1].quoteBars : [],
          style: style)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 段 1 つ。字の段は字下げの位置から、コードの段は字下げの位置からの地の中に字を置く。箇条書きの印は段の 1 行目に、
/// 引用の線は段の高さいっぱいに（次の段が同じ引用なら段の間も）引く。
private struct PrMarkdownBlockView: View {
  let block: PrCommentBlock
  let joining: [PrCommentBlock.QuoteBar]
  let style: PrMarkdownView.Style

  private var isCode: Bool { block.kind != .text }

  var body: some View {
    let pad = isCode ? style.codePadding : 0
    let font = style.bodyFont
    Text(Self.attributed(block, style: style))
      .lineSpacing(font.extraLeading(lineHeight: style.bodyLineHeight))
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
      .padding(pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        if isCode {
          RoundedRectangle(cornerRadius: style.codeCornerRadius)
            .fill(style.codeBackground)
        }
      }
      .padding(.leading, block.indent)
      .overlay(alignment: .topLeading) {
        ForEach(block.markers.indices, id: \.self) { index in
          let marker = block.markers[index]
          Text(marker.text)
            .font(Font(font as CTFont))
            .foregroundStyle(style.markerColor)
            .offset(x: marker.x, y: pad)
        }
      }
      .background(alignment: .topLeading) {
        GeometryReader { geometry in
          ForEach(block.quoteBars.indices, id: \.self) { index in
            let bar = block.quoteBars[index]
            Rectangle()
              .fill(style.quoteBarColor)
              .frame(
                width: style.quoteBarWidth,
                height: geometry.size.height + (joining.contains(bar) ? style.blockGap : 0)
              )
              .offset(x: bar.x)
          }
        }
      }
  }

  /// 段の字を、見え方ごとの字体・色・インラインコードの地・取り消し線・リンクの付いた文にする。
  private static func attributed(
    _ block: PrCommentBlock,
    style viewStyle: PrMarkdownView.Style
  ) -> AttributedString {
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
        run.backgroundColor = viewStyle.inlineCodeBackground
      }
      if block.strikes.contains(index) { run.strikethroughStyle = .single }
      if let link = block.links[index] { run.link = link }
      result += run
      start = end
    }
    return result
  }
}
