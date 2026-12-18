import SwiftUI

/// 0 ターン目ドラフトのカード直下の操作（3 CLI 溝切替と、選択中の CLI に異常があるときだけの 1 行案内）。
struct HarnessDraftFooterControlsView: View {
  let model: HarnessStreamModel

  @Environment(\.localization) private var localization

  var body: some View {
    let presentation = model.draftPresentation
    VStack(spacing: Theme.Layout.harnessDraftNoticeTopGap) {
      HarnessDraftCLIGrooveView(
        selected: presentation?.kind,
        statuses: presentation?.adapterStatuses ?? [:],
        onSelect: { model.selectDraftCLI($0) })
      if let problem = presentation?.selectedAdapterProblem {
        notice(problem)
      }
    }
    .padding(.top, Theme.Layout.harnessDraftGrooveTopGap)
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
  }

  private func notice(_ problem: HarnessAdapterError) -> some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(kind: .warning, width: 11, color: Color.theme.conflict)
      Text(verbatim: problem.localizedMessage(localization.language))
        .font(Font.theme.harnessDraftNotice)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Button {
        model.actions.onOpenAdapterSettings(problem.focusKind)
      } label: {
        Text(localization.string(.harnessActionConfigureAdapter))
          .font(Font.theme.harnessDraftNotice)
          .foregroundStyle(Color.theme.accentBright)
      }
      .buttonStyle(.plain)
      .fixedSize()
    }
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
  }
}

/// `claude | codex | agy` の溝切替。未導入の CLI も選べる（控えめに減光する）。
struct HarnessDraftCLIGrooveView: View {
  let selected: HarnessAgentKind?
  let statuses: [HarnessAgentKind: HarnessAdapterStatus]
  let onSelect: (HarnessAgentKind) -> Void

  var body: some View {
    HStack(spacing: Theme.Layout.harnessDraftGrooveItemGap) {
      ForEach(HarnessAgentKind.allCases, id: \.self) { kind in
        HarnessDraftCLIGrooveItem(
          kind: kind, isSelected: kind == selected,
          isAvailable: statuses[kind]?.isAvailable ?? false,
          onSelect: { onSelect(kind) })
      }
    }
    .padding(Theme.Layout.harnessDraftGroovePad)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessDraftGrooveRadius)
        .fill(
          Color.theme.harnessDraftGrooveBg.shadow(
            .inner(color: Color.theme.harnessDraftGrooveInset, radius: 1, x: 0, y: 1)))
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessDraftGrooveRadius)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    )
  }
}

private struct HarnessDraftCLIGrooveItem: View {
  let kind: HarnessAgentKind
  let isSelected: Bool
  let isAvailable: Bool
  let onSelect: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: onSelect) {
      Text(verbatim: kind.rawValue)
        .font(
          isSelected ? Font.theme.harnessDraftGrooveItemActive : Font.theme.harnessDraftGrooveItem
        )
        .foregroundStyle(foreground)
        .padding(.horizontal, Theme.Layout.harnessDraftGrooveItemPadX)
        .frame(height: Theme.Layout.harnessDraftGrooveItemHeight)
        .background { if isSelected { activeBackground } }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var foreground: Color {
    if isSelected { return Color.theme.textPrimary }
    if !isAvailable { return Color.theme.harnessTextSubtle }
    return isHovered ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  private var activeBackground: some View {
    RoundedRectangle(cornerRadius: Theme.Layout.harnessDraftGrooveItemRadius)
      .fill(
        Color.theme.harnessDraftGrooveActiveBg.shadow(
          .inner(color: Color.theme.harnessDraftGrooveActiveHighlight, radius: 0, x: 0, y: 1))
      )
      .shadow(color: Color.theme.harnessDraftGrooveActiveShadow, radius: 1, x: 0, y: 1)
  }
}
