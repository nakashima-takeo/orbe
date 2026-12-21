import SwiftUI

/// セッション一覧ポップオーバーの 1 行（DFS 深さインデント・状態グリフ・役割・モデル・待ち件数・稼働/休止・閲覧中タグ）。
struct HarnessSessionPaletteRowView: View {
  /// 深い階層でも役割名とモデルの表示幅を残すため、インデントはこの段数で頭打ちにする。
  static let maxVisualIndentDepth = 4

  let row: HarnessSessionsPaletteModel.Row

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if row.depth > 0 {
        Color.clear
          .frame(
            width: CGFloat(min(row.depth, Self.maxVisualIndentDepth))
              * Theme.Layout.harnessSessionPaletteIndent,
            height: 1)
      }
      HarnessSessionStateGlyph(
        state: row.summary.state,
        isSuspended: row.summary.isSuspended,
        size: Theme.Layout.harnessSessionPaletteGlyphSize
      )
      .frame(width: Theme.Layout.harnessLogDotWidth, alignment: .center)
      Text(verbatim: row.summary.id)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize()
      if let roleLabel {
        fontResolver.text(roleLabel, base: Theme.Typography.harnessLogBodyProse)
          .font(Font.theme.harnessLogBodyProse)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
          .layoutPriority(1)
      }
      HarnessModelPairView(
        parts: .modelPair(kind: row.summary.kind, model: row.summary.model),
        font: Theme.Typography.harnessMeta, modelColor: Color.theme.harnessTextSubtle,
        cliColor: Color.theme.harnessTextSubtle)
      Spacer(minLength: Theme.Space.step)
      if row.inquiryCount > 0 {
        Text(localization.format(.harnessSessionWaitingBadge, row.inquiryCount))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.stateWaiting)
          .fixedSize()
      }
      Text(
        localization.string(
          row.summary.isSuspended ? .harnessSessionSuspended : .harnessSessionRunning)
      )
      .font(Font.theme.harnessMeta)
      .foregroundStyle(
        row.summary.isSuspended ? Color.theme.harnessTextSubtle : Color.theme.textSecondary
      )
      .fixedSize()
      if row.isCurrent {
        PaletteTag(text: localization.string(.harnessSessionCurrentTag))
      }
    }
    .padding(.vertical, Theme.Space.hair)
  }

  /// 親は「親」、子は役割名（役割なしの子は無し）。
  private var roleLabel: String? {
    if row.summary.parentId == nil {
      return localization.string(.harnessBreadcrumbRootLabel)
    }
    return row.summary.role
  }
}
