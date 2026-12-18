import SwiftUI

/// 承認ポリシーポップオーバーの中身（任意の状態帯・固定 3 行・次ターン反映の案内）。
struct HarnessApprovalPolicyPopoverCard: View {
  let model: HarnessApprovalPolicyPaletteModel
  @FocusState private var focused: Bool
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      if let status = model.statusBand {
        HarnessPopoverStatusBand(status: status)
      }
      VStack(alignment: .leading, spacing: 1) {
        ForEach(HarnessApprovalPolicy.allCases, id: \.self) { policy in
          row(policy)
        }
        if model.state.hasRunningNextTurnApprovalSession {
          nextTurnNotice
        }
      }
      .padding(Theme.Layout.harnessPopoverListPad)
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

  private func row(_ policy: HarnessApprovalPolicy) -> some View {
    let isCurrent = policy == model.state.currentPolicy
    let selected = model.selectedPolicy == policy
    let isDanger = policy == .never
    return HStack(alignment: .top, spacing: Theme.Layout.harnessPopoverRowGap) {
      HarnessPopoverCheckSlot(isChecked: isCurrent)
        .padding(.top, 3)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 5) {
          if isDanger {
            MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
          }
          Text(l10n.string(policy.labelKey))
            .font(Font.theme.harnessPopoverPolicyTitle)
            .foregroundStyle(isDanger ? Color.theme.danger : Color.theme.textPrimary)
        }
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
