import SwiftUI

struct HarnessQueuePopoverCard: View {
  let model: HarnessQueuePopoverModel
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var listHeight: CGFloat = 0

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(spacing: 0) {
          ForEach(Array(model.inputs.enumerated()), id: \.element.id) { index, input in
            row(input, number: index + 1)
          }
        }
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .scrollIndicators(.automatic)
      .frame(
        height: min(listHeight, Theme.Layout.harnessPopoverListMaxHeight, max(0, maxListHeight))
      )
      .onChange(of: model.selectedId) { _, id in
        guard model.modality == .keyboard else { return }
        proxy.scrollTo(id)
      }
    }
    .padding(Theme.Layout.harnessQueueListPad + Theme.Stroke.hairline)
    .background(MouseMovedDetector { model.modality = .pointer })
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .harnessPopoverKeyCapture(
      hasField: false,
      onMove: { model.move($0) },
      onJump: { model.jump($0) },
      onActivate: { model.activate() },
      onBack: { model.onDismiss?() },
      onEscape: { model.onDismiss?() }
    )
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }

  private var maxListHeight: CGFloat {
    maxHeight - (Theme.Layout.harnessQueueListPad + Theme.Stroke.hairline) * 2
  }

  private func row(_ input: HarnessQueuedInput, number: Int) -> some View {
    let isSelected = model.selectedId == input.id
    let showsButton = isSelected && model.stream.canSendNow(input)
    return HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
      Text(verbatim: "\(number)")
        .font(Font.theme.harnessPopoverRowSubMono)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .fixedSize()
        .frame(width: Theme.Layout.harnessQueueNumberWidth, alignment: .trailing)
      HarnessQueuedInputText(
        shown: input.shown, font: Theme.Typography.harnessPopoverRow,
        commandFont: Theme.Typography.harnessPopoverRowMono
      )
      .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      HarnessSendNowButton(isSentByReturn: true) { model.sendNow(input) }
        .opacity(showsButton ? 1 : 0)
        .allowsHitTesting(showsButton)
        .accessibilityHidden(!showsButton)
    }
    .padding(.leading, Theme.Layout.harnessQueueRowPadLeading)
    .padding(.trailing, Theme.Layout.harnessQueueRowPadTrailing)
    .frame(height: Theme.Layout.harnessQueueRowHeight)
    .harnessPopoverRowBackground(isSelected: isSelected)
    .onHover { inside in if inside { model.hover(input) } }
    .onTapGesture { model.sendNow(input) }
  }
}
