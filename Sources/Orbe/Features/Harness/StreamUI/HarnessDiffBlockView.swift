import SwiftUI

/// ハーネスログ展開時の行差分ブロック（追加=青・削除=橙、コード本文は等幅 `textPrimary`）。
struct HarnessDiffBlockView: View {
  let path: String
  let result: HarnessDiffResult
  var allowsEditorInspect = true
  var isTruncatedSource = false
  var showsPathHeader = true

  @Environment(\.localization) private var localization
  @State private var viewportWidth: CGFloat = 0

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
        ScrollView(.horizontal) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(result.rows.indices, id: \.self) { index in
              rowView(result.rows[index])
            }
          }
          .frame(minWidth: viewportWidth, alignment: .leading)
        }
        .scrollIndicators(.never)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          viewportWidth = $0
        }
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

  @ViewBuilder
  private func rowView(_ row: HarnessDiffRow) -> some View {
    switch row {
    case .added(let lineNumber, let text):
      diffLine(
        lineNumber: lineNumber, sign: "+", signColor: Color.theme.diffAdded,
        background: Color.theme.harnessDiffAddedBg, text: text)
    case .removed(let lineNumber, let text):
      diffLine(
        lineNumber: lineNumber, sign: "-", signColor: Color.theme.diffRemoved,
        background: Color.theme.harnessDiffRemovedBg, text: text)
    case .context(let lineNumber, let text):
      diffLine(
        lineNumber: lineNumber, sign: " ", signColor: Color.theme.harnessTextSubtle,
        background: .clear, text: text)
    case .hunkSeparator(let skipped):
      Text(
        localization.plural(
          skipped, one: .harnessDiffHunkSkippedOne, other: .harnessDiffHunkSkippedOther)
      )
      .font(Font.theme.harnessMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .padding(.horizontal, Theme.Space.step)
      .padding(.vertical, Theme.Space.hair)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.theme.bgSunken)
    }
  }

  private func diffLine(
    lineNumber: Int,
    sign: String,
    signColor: Color,
    background: Color,
    text: String
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "\(lineNumber)")
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .frame(width: Theme.Layout.harnessDiffLineNumberWidth, alignment: .trailing)
        .padding(.trailing, Theme.Space.step)
      Text(verbatim: sign)
        .font(Font.theme.harnessDiffSign)
        .foregroundStyle(signColor)
        .frame(width: Theme.Layout.harnessDiffSignWidth, alignment: .leading)
      Text(verbatim: text)
        .font(Font.theme.harnessLogBodyCode)
        .foregroundStyle(Color.theme.textPrimary)
        .textSelection(.enabled)
        .fixedSize(horizontal: true, vertical: false)
    }
    .frame(minHeight: Theme.Layout.harnessDiffRowHeight, alignment: .leading)
    .padding(.leading, Theme.Space.tick)
    .padding(.trailing, Theme.Space.step)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(background)
  }
}
