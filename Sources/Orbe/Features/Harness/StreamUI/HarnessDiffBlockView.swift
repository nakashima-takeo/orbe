import SwiftUI

/// ハーネスログ展開時の行差分ブロック（追加=青・削除=橙、コード本文は等幅 `textPrimary`）。
struct HarnessDiffBlockView: View {
  let path: String
  let result: HarnessDiffResult
  var allowsEditorInspect = true
  var isTruncatedSource = false
  var showsPathHeader = true

  @Environment(\.localization) private var localization

  var body: some View {
    let displayPath =
      allowsEditorInspect
      ? HarnessTextSanitizer.sanitizeTitle(
        path, limit: HarnessTextSanitizer.maxToolTitleLimit)
      : HarnessTextSanitizer.sanitizeApprovalIdentifier(
        path, limit: HarnessTextSanitizer.maxToolTitleLimit)
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      if showsPathHeader, !displayPath.isEmpty {
        Text(verbatim: displayPath)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
          .padding(.bottom, Theme.Space.hair)
      }
      if result.isInputTooLarge || (result.rows.isEmpty && isTruncatedSource) {
        Text(
          localization.string(
            allowsEditorInspect ? .harnessDiffInputTooLarge : .harnessDiffInputTooLargePreview)
        )
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textMuted)
      } else if result.rows.isEmpty {
        Text(localization.string(.harnessDiffEmpty))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.textMuted)
      } else {
        HarnessDiffRowsView(rows: result.rows)
          .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        if result.truncatedRowCount > 0 {
          Text(
            localization.plural(
              result.truncatedRowCount,
              one: allowsEditorInspect
                ? .harnessDiffTruncatedNoticeOne : .harnessDiffTruncatedPreviewOne,
              other: allowsEditorInspect
                ? .harnessDiffTruncatedNoticeOther : .harnessDiffTruncatedPreviewOther
            )
          )
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.textMuted)
          .padding(.top, Theme.Space.tick)
        }
      }
    }
  }
}

/// 動かない下地（行番号・記号・背景・省略行）に、横スクロールする本文 1 枚を重ねた行一覧。
/// 両者は同じ行高 `harnessDiffRowHeight` から縦位置を決め、本文は省略行の分だけ段落前を空ける。
private struct HarnessDiffRowsView: View {
  let rows: [HarnessDiffRow]

  private static let rowHeight = Theme.Layout.harnessDiffRowHeight

  @Environment(\.localization) private var localization

  var body: some View {
    let lineNumberWidth = lineNumberWidth
    VStack(alignment: .leading, spacing: 0) {
      ForEach(rows.indices, id: \.self) { index in
        baseRow(rows[index], lineNumberWidth: lineNumberWidth)
      }
    }
    .overlay(alignment: .topLeading) {
      ScrollView(.horizontal) {
        HarnessSelectableTextRepresentable(config: bodyConfiguration)
          .padding(.trailing, Theme.Space.step)
      }
      .scrollIndicators(.never)
      .padding(
        .leading,
        Theme.Space.tick + lineNumberWidth + Theme.Space.step + Theme.Layout.harnessDiffSignWidth)
    }
  }

  private var lineNumberWidth: CGFloat {
    let sample = "\(rows.compactMap { $0.line?.number }.max() ?? 0)" as NSString
    let measured = ceil(sample.size(withAttributes: [.font: Theme.Typography.harnessMeta]).width)
    return max(Theme.Layout.harnessDiffLineNumberWidth, measured)
  }

  private var bodyConfiguration: HarnessSelectableTextView.ContentConfiguration {
    HarnessSelectableTextView.ContentConfiguration(
      attributedString: attributedBody,
      baseFont: Theme.Typography.harnessLogBodyCode,
      lineHeight: Self.rowHeight,
      wrapMode: .unwrapped,
      bleed: .zero,
      showsCaret: false,
      endsWithCodeChip: false
    )
  }

  private var attributedBody: NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = Self.rowHeight
    paragraph.maximumLineHeight = Self.rowHeight
    paragraph.lineBreakMode = .byClipping
    // 既定のタブ位置は 28pt 間隔で 12 個までしか無く、それより右のタブは間隔を指定しないと幅が 0 になる。
    paragraph.defaultTabInterval = 28
    let paragraphAfterSeparator = NSMutableParagraphStyle()
    paragraphAfterSeparator.setParagraphStyle(paragraph)
    paragraphAfterSeparator.paragraphSpacingBefore = Self.rowHeight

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
            .font: Theme.Typography.harnessLogBodyCode,
            .foregroundColor: Theme.Color.textPrimary,
            .paragraphStyle: followsSeparator ? paragraphAfterSeparator : paragraph,
          ]))
      followsSeparator = false
    }
    return result
  }

  @ViewBuilder
  private func baseRow(_ row: HarnessDiffRow, lineNumberWidth: CGFloat) -> some View {
    if let line = row.line {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: "\(line.number)")
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .frame(width: lineNumberWidth, alignment: .trailing)
          .padding(.trailing, Theme.Space.step)
        Text(verbatim: line.sign)
          .font(Font.theme.harnessDiffSign)
          .foregroundStyle(line.signColor)
          .frame(width: Theme.Layout.harnessDiffSignWidth, alignment: .leading)
      }
      .padding(.leading, Theme.Space.tick)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: Self.rowHeight)
      .background(line.background)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: "\(line.sign) \(line.number) \(line.text)"))
    } else if case .hunkSeparator(let skipped) = row {
      Text(
        localization.plural(
          skipped, one: .harnessDiffHunkSkippedOne, other: .harnessDiffHunkSkippedOther)
      )
      .font(Font.theme.harnessMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .lineLimit(1)
      .padding(.horizontal, Theme.Space.step)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: Self.rowHeight)
      .background(Color.theme.bgSunken)
    }
  }
}

extension HarnessDiffRow {
  fileprivate struct Line {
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
