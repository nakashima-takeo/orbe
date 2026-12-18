import SwiftUI

/// 子・孫セッション閲覧時のみスクロール領域直上へ固定表示するパンくずバー。
/// 状態軸（全 10 状態のグリフ・状態ピル）と休止軸（`isSuspended`）を直交して表す。
struct HarnessBreadcrumbBar: View {
  let crumbs: [HarnessBreadcrumbCrumb]
  let onSelectSession: (String?) -> Void

  @Environment(\.localization) private var localization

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
          if crumbs[index].isCurrent {
            HarnessBreadcrumbCurrentNode(crumb: crumbs[index])
              .layoutPriority(1)
          } else {
            HarnessBreadcrumbAncestorButton(crumb: crumbs[index], onSelect: onSelectSession)
          }
        }
      }
      .lineLimit(1)
      Spacer(minLength: Theme.Space.step)
      Text(localization.string(.harnessBreadcrumbInputHint))
        .font(Font.theme.harnessBreadcrumb)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
        .fixedSize()
    }
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .padding(.vertical, Theme.Layout.harnessBreadcrumbPadY)
    .frame(maxWidth: .infinity)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    }
  }
}

/// 祖先ノード（状態グリフ＋役割名）。クリックでそのセッションへ移る。
private struct HarnessBreadcrumbAncestorButton: View {
  let crumb: HarnessBreadcrumbCrumb
  let onSelect: (String?) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var isHovered = false

  var body: some View {
    Button {
      onSelect(crumb.targetSessionId)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        HarnessSessionStateGlyph(
          state: crumb.state,
          isSuspended: crumb.isSuspended,
          size: Theme.Layout.harnessBreadcrumbGlyphSize
        )
        fontResolver.text(
          crumb.label.resolve(with: localization), base: Theme.Typography.harnessBreadcrumb
        )
        .font(Font.theme.harnessBreadcrumb)
        .foregroundStyle(Color.theme.accentBright)
      }
      .padding(.horizontal, Theme.Layout.harnessBreadcrumbItemPadX)
      .padding(.vertical, Theme.Space.hair)
      .background(isHovered ? Color.theme.hoverFill : Color.clear)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessBreadcrumbItemRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}

/// 現在ノード（状態グリフ＋役割名＋状態ピル＋休止表示＋CLI・モデル）。
private struct HarnessBreadcrumbCurrentNode: View {
  let crumb: HarnessBreadcrumbCrumb

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      HarnessSessionStateGlyph(
        state: crumb.state,
        isSuspended: crumb.isSuspended,
        size: Theme.Layout.harnessBreadcrumbGlyphSize
      )
      fontResolver.text(
        crumb.label.resolve(with: localization), base: Theme.Typography.harnessBreadcrumbCurrent
      )
      .font(Font.theme.harnessBreadcrumbCurrent)
      .foregroundStyle(Color.theme.textPrimary)
      .lineLimit(1)
      .layoutPriority(1)
      if let pill = HarnessSessionPresentation.statePill(for: crumb.state) {
        statePill(
          localization.string(pill.label), foreground: pill.foreground,
          background: pill.background)
        if crumb.isSuspended {
          Text(verbatim: "· \(localization.string(.harnessBreadcrumbDormant))")
            .font(Font.theme.harnessBreadcrumb)
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .fixedSize()
        }
      } else if crumb.isSuspended {
        statePill(
          localization.string(.harnessBreadcrumbDormant),
          foreground: Color.theme.harnessTextSubtle, background: Color.theme.bgSunken)
      }
      if let pair = crumb.modelPair {
        HarnessModelPairView(
          parts: pair, font: Theme.Typography.harnessMeta,
          modelColor: Color.theme.harnessTextSubtle, cliColor: Color.theme.harnessTextSubtle)
      }
    }
  }

  private func statePill(_ label: String, foreground: Color, background: Color) -> some View {
    Text(verbatim: label)
      .font(Font.theme.harnessToolbarBadge)
      .foregroundStyle(foreground)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, 1)
      .background(background)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
      .fixedSize()
  }
}
