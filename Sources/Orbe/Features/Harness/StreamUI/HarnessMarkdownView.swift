import OrbeEditorCore
import SwiftUI

/// ハーネス単一ストリームの Assistant 本文を、PR コメント・概要と共通の変換層（`PrCommentMarkdown`）が
/// 組み立てた段列 `blocks` から描画する SwiftUI ビュー。本文は選択コピーでき、変換時に許可された
/// `http`/`https`/`mailto` リンクは共通 URL ルータ非経由で OS 既定アプリで開く。
struct HarnessMarkdownView: View {
  let blocks: [PrCommentBlock]

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Layout.harnessMarkdownBlockGap) {
      ForEach(blocks.indices, id: \.self) { index in
        HarnessMarkdownBlockView(
          block: blocks[index],
          joining: index + 1 < blocks.count ? blocks[index + 1].quoteBars : [])
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 段 1 つ。字の段は字下げの位置から、コードの段は字下げの位置からの地の中に字を置く。
/// 箇条書きの印は段の 1 行目に、引用の線は段の高さいっぱいに（次の段が同じ引用なら段の間も）引く。
private struct HarnessMarkdownBlockView: View {
  let block: PrCommentBlock
  let joining: [PrCommentBlock.QuoteBar]

  private var isCode: Bool { block.kind != .text }

  var body: some View {
    let pad = isCode ? Theme.Layout.harnessMarkdownCodePad : 0
    let font = Theme.Typography.harnessAssistantBody
    Text(Self.attributed(block))
      .lineSpacing(font.extraLeading(lineHeight: Theme.Typography.harnessAssistantBodyLineHeight))
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
      .padding(pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        if isCode {
          RoundedRectangle(cornerRadius: Theme.Layout.harnessMarkdownCodeRadius)
            .fill(Color.theme.harnessCodeBg)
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
            let height =
              geometry.size.height
              + (joining.contains(bar) ? Theme.Layout.harnessMarkdownBlockGap : 0)
            Rectangle()
              .fill(Color.theme.harnessLogGuide)
              .frame(width: Theme.Layout.harnessMarkdownQuoteBar, height: height)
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
      if block.inlineCodes.contains(index) {
        run.backgroundColor = Color.theme.harnessCodeBg
      }
      if block.strikes.contains(index) { run.strikethroughStyle = .single }
      if let link = block.links[index] { run.link = link }
      result += run
      start = end
    }
    return result
  }
}
