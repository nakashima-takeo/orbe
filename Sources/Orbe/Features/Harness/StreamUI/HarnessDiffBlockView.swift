import SwiftUI

/// 差分ブロックに出る文字列。
enum HarnessDiffText {
  static func displayPath(_ path: String, isApplied: Bool) -> String {
    isApplied
      ? HarnessTextSanitizer.sanitizeTitle(path, limit: HarnessTextSanitizer.maxToolTitleLimit)
      : HarnessTextSanitizer.sanitizeApprovalIdentifier(
        path, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  /// 本文 1 枚に出る文字列（省略行を除く）。本文を出さない差分では空。
  static func body(of result: HarnessDiffResult) -> String {
    guard !result.isInputTooLarge else { return "" }
    return result.rows.compactMap(\.lineText).joined(separator: "\n")
  }
}

/// ハーネスログ展開時の行差分ブロック（追加=青・削除=橙、コード本文は等幅 `textPrimary`）。
struct HarnessDiffBlockView: View {
  let path: String
  let result: HarnessDiffResult
  /// 適用済みの差分を開く口。`nil` は未適用で、どこも押せない。
  var link: HarnessDiffLink?
  var isTruncatedSource = false
  var showsPathHeader = true

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    let displayPath = HarnessDiffText.displayPath(path, isApplied: link != nil)
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      if showsPathHeader, !displayPath.isEmpty {
        pathHeader(displayPath)
          .harnessSearchPart(.path)
          .font(textMetrics.font(Theme.Typography.harnessMeta))
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.bottom, Theme.Space.hair)
      }
      if result.isInputTooLarge || (result.rows.isEmpty && isTruncatedSource) {
        notice(
          localization.string(
            link == nil ? .harnessDiffInputTooLargePreview : .harnessDiffInputTooLarge),
          line: nil)
      } else if result.rows.isEmpty {
        Text(localization.string(.harnessDiffEmpty))
          .font(textMetrics.font(Theme.Typography.harnessMeta))
          .foregroundStyle(Color.theme.textMuted)
      } else {
        HarnessDiffRowsView(rows: result.rows, link: link)
          .harnessSearchPart(.text)
          .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        if result.truncatedRowCount > 0 {
          notice(
            localization.plural(
              result.truncatedRowCount,
              one: link == nil ? .harnessDiffTruncatedPreviewOne : .harnessDiffTruncatedNoticeOne,
              other: link == nil
                ? .harnessDiffTruncatedPreviewOther : .harnessDiffTruncatedNoticeOther
            ),
            line: result.rows.last { $0.newLineNumber != nil }?.newLineNumber
          )
          .padding(.top, Theme.Space.tick)
        }
      }
    }
  }

  @ViewBuilder
  private func pathHeader(_ displayPath: String) -> some View {
    if let link {
      HarnessFileLinkText(text: displayPath, copyText: displayPath) {
        link.open(suggestedLine: result.firstChangedLineNumber)
      }
      .help(localization.format(.harnessOpenFileHelp, displayPath))
    } else {
      HarnessSearchableText(string: displayPath)
        .foregroundStyle(Color.theme.textMuted)
        .textSelection(.enabled)
    }
  }

  /// 会話の文字列ではないので、検索の一致を塗らない。
  @ViewBuilder
  private func notice(_ text: String, line: Int?) -> some View {
    Group {
      if let link {
        HarnessFileLinkText(text: text) { link.open(suggestedLine: line) }
      } else {
        Text(verbatim: text).foregroundStyle(Color.theme.textMuted)
      }
    }
    .environment(\.harnessSearchScope, nil)
    .font(textMetrics.font(Theme.Typography.harnessMeta))
  }
}

extension HarnessDiffResult {
  /// 最初の追加行、無ければ最初の文脈行の、新しい側の行番号。
  fileprivate var firstChangedLineNumber: Int? {
    let added = rows.first { if case .added = $0 { true } else { false } }
    return (added ?? rows.first { $0.newLineNumber != nil })?.newLineNumber
  }
}

/// 動かない下地（行番号・記号・背景・省略行）に、横スクロールする本文 1 枚を重ねた行一覧。
/// 両者は同じ行高 `harnessDiffRowHeight` から縦位置を決め、本文は省略行の分だけ段落前を空ける。
private struct HarnessDiffRowsView: View {
  let rows: [HarnessDiffRow]
  let link: HarnessDiffLink?

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    let lineNumberWidth = lineNumberWidth
    VStack(alignment: .leading, spacing: 0) {
      ForEach(rows.indices, id: \.self) { index in
        baseRow(rows[index], lineNumberWidth: lineNumberWidth)
      }
    }
    .overlay(alignment: .topLeading) {
      ScrollView(.horizontal) {
        HarnessSelectableText(config: bodyConfiguration)
          .padding(.trailing, Theme.Space.step)
      }
      .scrollIndicators(.never)
      .padding(.leading, Theme.Space.tick + lineNumberWidth + Theme.Space.step + signWidth)
    }
  }

  private var rowHeight: CGFloat {
    textMetrics.rowHeight(Theme.Layout.harnessDiffRowHeight)
  }

  private var signWidth: CGFloat {
    textMetrics.length(Theme.Layout.harnessDiffSignWidth)
  }

  private var lineNumberWidth: CGFloat {
    let sample = "\(rows.compactMap { $0.line?.number }.max() ?? 0)" as NSString
    let font = textMetrics.nsFont(Theme.Typography.harnessMeta)
    let measured = ceil(sample.size(withAttributes: [.font: font]).width)
    return max(textMetrics.length(Theme.Layout.harnessDiffLineNumberWidth), measured)
  }

  private var bodyConfiguration: HarnessSelectableTextView.ContentConfiguration {
    HarnessSelectableTextView.ContentConfiguration(
      attributedString: attributedBody,
      baseFont: textMetrics.nsFont(Theme.Typography.harnessLogBodyCode),
      lineHeight: rowHeight,
      textMetrics: textMetrics,
      wrapMode: .unwrapped,
      bleed: .zero,
      showsCaret: false,
      endsWithCodeChip: false
    )
  }

  private var attributedBody: NSAttributedString {
    let font = textMetrics.nsFont(Theme.Typography.harnessLogBodyCode)
    let paragraph = textMetrics.codeParagraph(lineHeight: rowHeight)
    let paragraphAfterSeparator = NSMutableParagraphStyle()
    paragraphAfterSeparator.setParagraphStyle(paragraph)
    paragraphAfterSeparator.paragraphSpacingBefore = rowHeight

    let result = NSMutableAttributedString()
    let lastLineIndex = rows.lastIndex { $0.line != nil }
    var followsSeparator = false
    for (index, row) in rows.enumerated() {
      guard let line = row.line else {
        followsSeparator = true
        continue
      }
      result.append(
        NSAttributedString(
          string: index == lastLineIndex ? line.text : line.text + "\n",
          attributes: [
            .font: font,
            .foregroundColor: Theme.Color.textPrimary,
            .paragraphStyle: followsSeparator ? paragraphAfterSeparator : paragraph,
          ]))
      followsSeparator = false
    }
    return result
  }

  @ViewBuilder
  private func baseRow(
    _ row: HarnessDiffRow, lineNumberWidth: CGFloat
  ) -> some View {
    if let line = row.line {
      HarnessDiffBaseRowView(
        line: line, lineNumberWidth: lineNumberWidth, signWidth: signWidth, rowHeight: rowHeight,
        link: row.newLineNumber == nil ? nil : link)
    } else if case .hunkSeparator(let skipped) = row {
      Text(
        localization.plural(
          skipped, one: .harnessDiffHunkSkippedOne, other: .harnessDiffHunkSkippedOther)
      )
      .font(textMetrics.font(Theme.Typography.harnessMeta))
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .lineLimit(1)
      .padding(.horizontal, Theme.Space.step)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: rowHeight)
      .background(Color.theme.bgSunken)
    }
  }
}

/// 1 行分の下地（行番号・記号・全幅の背景）。行番号と記号の幅だけが押せる。ホバーの状態を 1 行に閉じ、ポインタの移動で
/// 行一覧と本文を作り直さない。
private struct HarnessDiffBaseRowView: View {
  let line: HarnessDiffRow.Line
  let lineNumberWidth: CGFloat
  let signWidth: CGFloat
  let rowHeight: CGFloat
  let link: HarnessDiffLink?

  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovered = false

  var body: some View {
    gutter
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(line.background)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: "\(line.sign) \(line.number) \(line.text)"))
      .modifier(
        HarnessDiffRowAccessibility(open: link.map { link in { link.open(line: line.number) } }))
  }

  @ViewBuilder
  private var gutter: some View {
    if let link {
      Button {
        link.open(line: line.number)
      } label: {
        gutterLabel
      }
      .buttonStyle(.plain)
      .pointerStyle(.link)
      .onHover { isHovered = $0 }
    } else {
      gutterLabel
    }
  }

  private var gutterLabel: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "\(line.number)")
        .font(textMetrics.font(Theme.Typography.harnessMeta))
        .foregroundStyle(isHovered ? Color.theme.accentBright : Color.theme.harnessTextSubtle)
        .frame(width: lineNumberWidth, alignment: .trailing)
        .padding(.trailing, Theme.Space.step)
      Text(verbatim: line.sign)
        .font(textMetrics.font(Theme.Typography.harnessDiffSign))
        .foregroundStyle(line.signColor)
        .frame(width: signWidth, alignment: .leading)
    }
    .padding(.leading, Theme.Space.tick)
    .frame(height: rowHeight)
    .contentShape(Rectangle())
  }
}

/// 押せる行だけを、行全体で 1 つのボタンとして読み上げる。
private struct HarnessDiffRowAccessibility: ViewModifier {
  let open: (() -> Void)?

  func body(content: Content) -> some View {
    if let open {
      content
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    } else {
      content
    }
  }
}

extension HarnessDiffRow {
  /// 新しい側の行番号。削除行と省略行では `nil`。
  fileprivate var newLineNumber: Int? {
    switch self {
    case .added(let number, _), .context(let number, _): number
    case .removed, .hunkSeparator: nil
    }
  }

  /// 省略行では `nil`。
  fileprivate var lineText: String? {
    switch self {
    case .added(_, let text), .removed(_, let text), .context(_, let text): text
    case .hunkSeparator: nil
    }
  }

  fileprivate struct Line: Equatable {
    let number: Int
    let text: String
    let sign: String
    let signColor: Color
    let background: Color
  }

  /// 省略行では `nil`。
  fileprivate var line: Line? {
    switch self {
    case .added(let number, let text):
      Line(
        number: number, text: text, sign: "+", signColor: Color.theme.diffAdded,
        background: Color.theme.harnessDiffAddedBg)
    case .removed(let number, let text):
      Line(
        number: number, text: text, sign: "-", signColor: Color.theme.diffRemoved,
        background: Color.theme.harnessDiffRemovedBg)
    case .context(let number, let text):
      Line(
        number: number, text: text, sign: " ", signColor: Color.theme.harnessTextSubtle,
        background: .clear)
    case .hunkSeparator:
      nil
    }
  }
}
