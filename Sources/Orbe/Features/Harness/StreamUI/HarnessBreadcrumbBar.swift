import SwiftUI

/// 子・孫セッション閲覧時のみスクロール領域直上へ固定表示するパンくずバー。
struct HarnessBreadcrumbBar: View {
  let crumbs: [HarnessBreadcrumbCrumb]
  let onSelectSession: (String?) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      HStack(spacing: Theme.Space.note) {
        ForEach(crumbs.indices, id: \.self) { index in
          if index > 0 {
            MarkGlyph(
              kind: .chevronRight,
              width: Theme.Layout.harnessLogChevronSize,
              color: Color.theme.harnessTextSubtle
            )
          }
          crumbView(crumbs[index])
        }
      }
      .lineLimit(1)
      Spacer(minLength: Theme.Space.step)
      Text(localization.string(.harnessBreadcrumbInputHint))
        .font(Font.theme.harnessBreadcrumb)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .padding(.top, Theme.Layout.harnessBreadcrumbPadTop)
    .padding(.bottom, Theme.Layout.harnessBreadcrumbPadBottom)
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private func crumbView(_ crumb: HarnessBreadcrumbCrumb) -> some View {
    let text = crumb.label.resolve(with: localization)
    if crumb.isCurrent {
      HStack(spacing: Theme.Space.note) {
        fontResolver.text(text, base: Theme.Typography.harnessBreadcrumb)
          .font(Font.theme.harnessBreadcrumb)
          .foregroundStyle(Color.theme.textPrimary)
        if let meta = crumb.meta {
          Text(verbatim: meta)
            .font(Font.theme.harnessBreadcrumb)
            .foregroundStyle(Color.theme.harnessTextSubtle)
        }
        if crumb.isSuspended {
          Text(verbatim: "· \(localization.string(.harnessBreadcrumbDormant))")
            .font(Font.theme.harnessBreadcrumb)
            .foregroundStyle(Color.theme.harnessTextSubtle)
        }
      }
    } else {
      Button {
        onSelectSession(crumb.targetSessionId)
      } label: {
        fontResolver.text(text, base: Theme.Typography.harnessBreadcrumb)
          .font(Font.theme.harnessBreadcrumb)
          .foregroundStyle(Color.theme.accentBright)
      }
      .buttonStyle(.plain)
    }
  }
}
