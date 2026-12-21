import SwiftUI

/// ハーネス設定の 1 行（題・補足・右端の値・シェブロン）。継承中の値は淡色で描く。
struct HarnessSettingsRowContent: View {
  let title: String
  var meta: String?
  var trailingMeta: String?
  var inherited = false
  var showsChevron = true
  /// リポジトリ層がユーザー層を上書きしている印。
  var overridesUser = false

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(inherited ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      if overridesUser {
        MarkGlyph(kind: .arrowUp, width: 8, color: Color.theme.accentBright)
      }
      if let meta, !meta.isEmpty {
        fontResolver.text(meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      if let trailingMeta, !trailingMeta.isEmpty {
        fontResolver.text(trailingMeta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if showsChevron {
        Text("›")
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textMuted)
      }
    }
  }
}
