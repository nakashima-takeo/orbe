import SwiftUI

/// 承認ポリシーポップオーバーの中身（任意の状態帯・固定 3 行・次ターン反映の案内）。器（`GlassPanel`）と位置は
/// `HarnessAnchoredPopoverOverlay` が与える。
struct HarnessApprovalPolicyPopoverCard: View {
  let model: HarnessApprovalPolicyPaletteModel
  /// 器に許す最大の高さ。状態帯は上端に固定し、選択肢と案内は残りの高さと `310pt` の小さい方で内部スクロールする。
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var listHeight: CGFloat = 0
  @State private var chromeHeight: CGFloat = 0
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      if let status = model.statusBand {
        HarnessPopoverStatusBand(status: status)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            chromeHeight = $0
          }
      }
      list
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

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(HarnessApprovalPolicy.allCases, id: \.self) { policy in
            row(policy).id(policy)
          }
          if model.state.hasRunningNextTurnApprovalSession {
            nextTurnNotice
          }
        }
        .padding(Theme.Layout.harnessPopoverListPad)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .scrollIndicators(.automatic)
      .frame(
        height: min(
          listHeight, Theme.Layout.harnessPopoverListMaxHeight,
          max(0, maxHeight - effectiveChromeHeight))
      )
      .onChange(of: model.selectedPolicy) { _, policy in
        guard let policy, model.modality == .keyboard else { return }
        proxy.scrollTo(policy)
      }
    }
  }

  /// 状態帯の実測高さ（状態帯が消えたあとに古い実測値を引かない）。
  private var effectiveChromeHeight: CGFloat {
    model.statusBand == nil ? 0 : chromeHeight
  }

  private func row(_ policy: HarnessApprovalPolicy) -> some View {
    let isCurrent = policy == model.state.currentPolicy
    let selected = model.selectedPolicy == policy
    return HStack(alignment: .top, spacing: Theme.Layout.harnessPopoverRowGap) {
      HarnessPopoverCheckSlot(isChecked: isCurrent)
        .padding(.top, 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(l10n.string(policy.labelKey))
          .font(Font.theme.harnessPopoverPolicyTitle)
          .foregroundStyle(policy == .never ? Color.theme.stateWaiting : Color.theme.textPrimary)
        Text(l10n.string(policy.descriptionKey))
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverPolicyPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverPolicyPadY)
    .harnessPopoverRowBackground(isSelected: selected, isEnabled: model.isEnabled)
    .onHover { inside in if inside { model.hover(policy) } }
    .onTapGesture { model.tap(policy) }
  }

  private var nextTurnNotice: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
      MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
      Text(l10n.string(.harnessApprovalPaletteNextTurnNotice))
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, Theme.Space.note)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessPopoverRowRadius)
        .fill(Color.theme.harnessBannerWarningBg)
    )
    .padding(.top, Theme.Space.tick)
  }
}
