import OrbeEditorCore
import SwiftUI

/// ハーネス単一ストリームの Assistant 本文を、PR コメント・概要と共通の変換層（`PrCommentMarkdown`）が
/// 組み立てた段列 `blocks` から描画する SwiftUI ビュー。本文は選択コピーでき、変換時に許可された
/// `http`/`https`/`mailto` リンクは共通 URL ルータ非経由で OS 既定アプリで開く。
/// 生成中は最終段の末尾行の直後へ点滅キャレットを描く（本文の文字列は変えない）。
struct HarnessMarkdownView: View {
  let blocks: [PrCommentBlock]
  var showsStreamingCaret = false
  var isStaticPreview = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Layout.harnessMarkdownBlockGap) {
      ForEach(blocks.indices, id: \.self) { index in
        HarnessMarkdownBlockView(
          block: blocks[index],
          joining: index + 1 < blocks.count ? blocks[index + 1].quoteBars : [],
          caret: showsStreamingCaret && index == blocks.count - 1
            ? HarnessStreamingCaret(isStatic: isStaticPreview) : nil)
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
  let caret: HarnessStreamingCaret?

  private var isCode: Bool { block.kind != .text }

  var body: some View {
    let pad = isCode ? Theme.Layout.harnessMarkdownCodePad : 0
    let font = Theme.Typography.harnessAssistantBody
    Text(Self.attributed(block))
      .lineSpacing(font.extraLeading(lineHeight: Theme.Typography.harnessAssistantBodyLineHeight))
      .modifier(HarnessStreamingCaretModifier(caret: caret))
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

/// 生成中キャレットの表示指定。`isStatic` は固定時刻プレビューで点滅させず常時表示にする。
struct HarnessStreamingCaret: Equatable {
  let isStatic: Bool
}

/// 生成中キャレットを付ける段の `Text` へ描画器を差し込む。点滅は定数エポック起点の周期で刻み、
/// 本文の更新で位相が飛ばないようにする。Reduce Motion と固定時刻プレビューでは常時表示。
private struct HarnessStreamingCaretModifier: ViewModifier {
  let caret: HarnessStreamingCaret?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let blinkEpoch = Date(timeIntervalSinceReferenceDate: 0)
  private static let blinkHalfPeriod = Theme.Motion.blink / 2

  func body(content: Content) -> some View {
    if let caret {
      if caret.isStatic || reduceMotion {
        content
          .textRenderer(StreamingCaretTextRenderer(isCaretVisible: true))
          .padding(.trailing, StreamingCaretTextRenderer.trailingExtent)
      } else {
        TimelineView(.periodic(from: Self.blinkEpoch, by: Self.blinkHalfPeriod)) { timeline in
          content
            .textRenderer(
              StreamingCaretTextRenderer(isCaretVisible: Self.isVisible(at: timeline.date)))
        }
        .padding(.trailing, StreamingCaretTextRenderer.trailingExtent)
      }
    } else {
      content
    }
  }

  static func isVisible(at date: Date) -> Bool {
    let step = Int((date.timeIntervalSince(blinkEpoch) / blinkHalfPeriod).rounded(.down))
    return step.isMultiple(of: 2)
  }
}

/// 本文の行をそのまま描き、最終行の字幅の直後へ角丸の縦棒キャレットを重ねる描画器。
struct StreamingCaretTextRenderer: TextRenderer {
  let isCaretVisible: Bool

  /// キャレットが本文の右へはみ出す幅（字との間隔＋棒の幅）。
  static let trailingExtent =
    Theme.Layout.harnessStreamCaretLeadingGap + Theme.Layout.harnessStreamCaretWidth

  var displayPadding: EdgeInsets {
    EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: Self.trailingExtent)
  }

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      context.draw(line)
    }
    guard isCaretVisible, let bounds = layout.last?.typographicBounds else { return }
    context.fill(
      Path(
        roundedRect: Self.caretRect(lineBounds: bounds),
        cornerRadius: Theme.Layout.harnessStreamCaretRadius),
      with: .color(Color.theme.stateWorking)
    )
  }

  /// 最終行の字幅の右端から間隔を空け、行の字面（ascent〜descent）の中央へ縦棒を置く。
  static func caretRect(lineBounds bounds: Text.Layout.TypographicBounds) -> CGRect {
    let height = Theme.Layout.harnessStreamCaretHeight
    let centerY = bounds.origin.y - (bounds.ascent - bounds.descent) / 2
    return CGRect(
      x: bounds.origin.x + bounds.width + Theme.Layout.harnessStreamCaretLeadingGap,
      y: centerY - height / 2,
      width: Theme.Layout.harnessStreamCaretWidth,
      height: height
    )
  }
}
