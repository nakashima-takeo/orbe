import SwiftUI

/// セッション一覧ポップオーバーの中身（親・子・孫の DFS 先行順）。
struct HarnessSessionsPopoverCard: View {
  let model: HarnessSessionsPaletteModel
  /// 器に許す最大の高さ（一覧はこれと `310pt` の小さい方で内部スクロールする）。
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var listHeight: CGFloat = 0
  @Environment(\.localization) private var l10n

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          if model.rows.isEmpty {
            Text(l10n.string(.harnessSessionsPaletteEmpty))
              .font(Font.theme.harnessPopoverRowSub)
              .foregroundStyle(Color.theme.textMuted)
              .frame(maxWidth: .infinity)
              .padding(.vertical, Theme.Space.bar)
          }
          ForEach(model.rows, id: \.summary.id) { row in
            rowView(row).id(row.summary.id)
          }
        }
        .padding(Theme.Layout.harnessPopoverListPad)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .frame(height: min(listHeight, Theme.Layout.harnessPopoverListMaxHeight, maxHeight))
      .onChange(of: model.selectedId) { _, id in
        guard let id, model.modality == .keyboard else { return }
        proxy.scrollTo(id)
      }
    }
    .background(MouseMovedDetector { model.modality = .pointer })
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .harnessPopoverKeyCapture(
      hasField: false,
      onMove: { model.move($0) },
      onJump: { model.jump($0) },
      onActivate: { model.activate() },
      onEscape: { model.onDismiss?() }
    )
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }

  private func rowView(_ row: HarnessSessionsPaletteModel.Row) -> some View {
    let isSelected = model.selectedId == row.summary.id
    return HarnessSessionPaletteRowView(row: row, isSelected: isSelected)
      .padding(.horizontal, Theme.Layout.harnessPopoverRowPadX)
      .padding(.vertical, Theme.Layout.harnessPopoverSessionRowPadY)
      .harnessPopoverRowBackground(isSelected: isSelected)
      .onHover { inside in if inside { model.hover(row.summary.id) } }
      .onTapGesture { model.tap(row.summary.id) }
  }
}
