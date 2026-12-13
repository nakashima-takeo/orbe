import SwiftUI

/// `sessions` パレットの 1 行カスタムビュー（DFS 深さインデント・状態グリフ・役割・モデル・待ち件数・稼働/休止・閲覧中タグ）。
struct HarnessSessionPaletteRowView: View {
  let row: HarnessSessionsPaletteModel.Row

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if row.depth > 0 {
        Color.clear
          .frame(width: CGFloat(row.depth) * Theme.Layout.harnessSessionPaletteIndent, height: 1)
      }
      stateGlyph
        .frame(width: Theme.Layout.harnessLogDotWidth, alignment: .center)
      Text(verbatim: row.summary.id)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize()
      fontResolver.text(roleLabel, base: Theme.Typography.harnessLogBodyProse)
        .font(Font.theme.harnessLogBodyProse)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .layoutPriority(1)
      Text(verbatim: modelLabel)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.step)
      if row.inquiryCount > 0 {
        Text(localization.format(.harnessSessionWaitingBadge, row.inquiryCount))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.stateWaiting)
          .fixedSize()
      }
      Text(
        localization.string(
          row.summary.isConnected ? .harnessSessionRunning : .harnessSessionSuspended)
      )
      .font(Font.theme.harnessMeta)
      .foregroundStyle(
        row.summary.isConnected ? Color.theme.textSecondary : Color.theme.harnessTextSubtle
      )
      .fixedSize()
      if row.isCurrent {
        PaletteTag(text: localization.string(.harnessSessionCurrentTag))
      }
    }
    .padding(.vertical, Theme.Space.hair)
  }

  private var roleLabel: String {
    if row.summary.parentId == nil {
      return localization.string(.harnessBreadcrumbRootLabel)
    }
    return row.summary.role ?? ""
  }

  private var modelLabel: String {
    if let model = row.summary.model, !model.isEmpty {
      return "\(row.summary.kind.rawValue) · \(model)"
    }
    return row.summary.kind.rawValue
  }

  @ViewBuilder
  private var stateGlyph: some View {
    let size = Theme.Layout.harnessSessionPaletteGlyphSize
    switch row.summary.state {
    case .connecting, .working, .waitingChild, .waitingParent:
      StatusGlyphView(kind: .working, size: size)
    case .permission, .waitingUser:
      StatusGlyphView(kind: .waiting, size: size)
    case .done:
      StatusGlyphView(kind: .done, size: size)
    case .failed:
      MarkGlyph(kind: .failure, width: Theme.Layout.harnessLogGlyphSize, color: Color.theme.danger)
    case .idle, .cancelled:
      StatusGlyphView(kind: .idle, size: size)
    }
  }
}
