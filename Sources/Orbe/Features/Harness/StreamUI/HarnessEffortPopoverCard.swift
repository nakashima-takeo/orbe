import SwiftUI

struct HarnessEffortPopoverCard: View {
  let model: HarnessEffortPaletteModel
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var chromeHeight: CGFloat = 0
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        if let status = model.statusBand {
          HarnessPopoverStatusBand(status: status)
        }
        Text(l10n.string(.harnessEffortConversationHeading))
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.textMuted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, Theme.Layout.harnessPopoverSearchPadY)
          .padding(.horizontal, Theme.Layout.harnessEffortHeadingPadX)
          .padding(.bottom, Theme.Layout.harnessEffortHeadingPadBottom)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        chromeHeight = $0
      }
      HarnessEffortListView(
        content: model.content, selection: model.selection, maxHeight: maxHeight - chromeHeight,
        isEnabled: model.isEnabled, onHover: { model.hover($0) }, onTap: { model.tap($0) })
    }
    .background(MouseMovedDetector { model.selection.modality = .pointer })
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
}
