import SwiftUI

/// 許可型確認カードの下端応答行（動的 3 段ボタン＋外側キーボード選択輪郭・右端自動許可リンク・選択肢 0 件時中断ボタン）。
struct HarnessInquiryPermissionActionsView: View {
  let inquiryId: String
  let options: [HarnessACPPermissionOption]
  let selectedButtonIndex: Int?
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  private static let optionButtonMaxWidth: CGFloat = 240

  @Environment(\.localization) private var localization
  @State private var hoveredOptionIndex: Int?
  @State private var isElevateHovered = false
  @State private var isInterruptHovered = false

  var body: some View {
    if options.isEmpty {
      emptyOptionsView
    } else {
      let isPolicyBusy = model.isApprovalPolicyBusy
      let isDockActive = stream.focusCoordinator.activeFocus == .dock
      let showsElevateLink = stream.isLive && stream.approvalPolicy != .never
      Group {
        if showsElevateLink {
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Theme.Space.step) {
              optionButtonsWrap(isDockActive: isDockActive, isPolicyBusy: isPolicyBusy)
                .frame(maxWidth: .infinity, alignment: .leading)
              elevateToNeverLink(isPolicyBusy: isPolicyBusy)
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.note) {
              optionButtonsWrap(isDockActive: isDockActive, isPolicyBusy: isPolicyBusy)
                .frame(maxWidth: .infinity, alignment: .leading)
              HStack(spacing: 0) {
                Spacer(minLength: 0)
                elevateToNeverLink(isPolicyBusy: isPolicyBusy)
                  .fixedSize()
              }
            }
          }
        } else {
          optionButtonsWrap(isDockActive: isDockActive, isPolicyBusy: isPolicyBusy)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.top, Theme.Space.hair)
    }
  }

  private func optionButtonsWrap(isDockActive: Bool, isPolicyBusy: Bool) -> some View {
    TaskPaletteWrapLayout(spacing: Theme.Space.note, lineSpacing: Theme.Space.note) {
      ForEach(options.indices, id: \.self) { idx in
        permissionOptionButton(
          index: idx,
          option: options[idx],
          isKeyboardSelected: isDockActive && selectedButtonIndex == idx,
          isPolicyBusy: isPolicyBusy
        )
      }
    }
  }

  private var emptyOptionsView: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(localization.string(.harnessInquiryNoPermissionOptions))
        .font(Font.theme.harnessInquiryDescription)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
      Button {
        model.interruptFromClick(inquiryId: inquiryId)
      } label: {
        Text(localization.string(.harnessInquiryInterrupt))
          .font(Font.theme.harnessButton)
          .foregroundStyle(isInterruptHovered ? Color.theme.danger : Color.theme.textMuted)
          .padding(.horizontal, Theme.Space.step)
          .frame(height: Theme.Layout.harnessInquiryButtonHeight)
          .background(isInterruptHovered ? Color.theme.tintRed : .clear)
          .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.leading, -Theme.Space.step)
      .onHover { isInterruptHovered = $0 }
    }
  }

  private func elevateToNeverLink(isPolicyBusy: Bool) -> some View {
    let isHovered = !isPolicyBusy && isElevateHovered
    return Button {
      model.elevateToNoConfirmationFromClick(inquiryId: inquiryId)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if isPolicyBusy {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
        }
        Text(localization.string(.harnessInquiryElevateToNever))
          .font(Font.theme.harnessInquiryMeta)
          .foregroundStyle(isHovered ? Color.theme.danger : Color.theme.textMuted)
          .lineLimit(1)
      }
      .padding(.horizontal, Theme.Space.step)
      .frame(height: Theme.Layout.harnessInquiryButtonHeight)
      .background(isHovered ? Color.theme.tintRed : .clear)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
      .opacity(isPolicyBusy ? 0.72 : 1)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isPolicyBusy)
    .help(localization.string(.harnessInquiryElevateToNeverHelp))
    .onHover { isElevateHovered = $0 }
  }

  private func permissionOptionButton(
    index: Int,
    option: HarnessACPPermissionOption,
    isKeyboardSelected: Bool,
    isPolicyBusy: Bool
  ) -> some View {
    let isHovered = !isPolicyBusy && hoveredOptionIndex == index
    let style = buttonStyle(for: option.kind, isHovered: isHovered, isPolicyBusy: isPolicyBusy)
    let ringOffset = Theme.Layout.harnessInquiryFocusRingOffset
    let ringStroke = Theme.Stroke.focusRing
    return Button {
      model.submitPermissionFromClick(inquiryId: inquiryId, optionId: option.optionId)
    } label: {
      Text(verbatim: option.name)
        .font(style.isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
        .foregroundStyle(style.textColor)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, Theme.Layout.harnessInquiryButtonPadX)
        .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        .frame(maxWidth: Self.optionButtonMaxWidth)
        .background(style.background)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
        .overlay {
          if !isPolicyBusy, isKeyboardSelected {
            RoundedRectangle(
              cornerRadius: Theme.Layout.harnessButtonRadius + ringOffset + ringStroke
            )
            .strokeBorder(Color.theme.accentBright, lineWidth: ringStroke)
            .padding(-(ringOffset + ringStroke))
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isPolicyBusy)
    .help(option.name)
    .onHover {
      hoveredOptionIndex = $0 ? index : (hoveredOptionIndex == index ? nil : hoveredOptionIndex)
    }
  }

  private struct OptionButtonStyle {
    let isPrimary: Bool
    let textColor: Color
    let background: Color
  }

  private func buttonStyle(
    for kind: HarnessACPPermissionOptionKind,
    isHovered: Bool,
    isPolicyBusy: Bool
  ) -> OptionButtonStyle {
    if isPolicyBusy {
      return OptionButtonStyle(
        isPrimary: false,
        textColor: Color.theme.textMuted,
        background: Color.theme.bgSunken
      )
    }
    return switch kind {
    case .allowOnce:
      OptionButtonStyle(
        isPrimary: true,
        textColor: Color.theme.onAccent,
        background: isHovered ? Color.theme.accentBright : Color.theme.accentPrimary
      )
    case .allowAlways, .unknown:
      OptionButtonStyle(
        isPrimary: false,
        textColor: Color.theme.textPrimary,
        background: Color.theme.surfaceInk.opacity(
          isHovered
            ? Theme.Opacity.harnessButtonSecondaryHover : Theme.Opacity.harnessButtonSecondary)
      )
    case .rejectOnce, .rejectAlways:
      OptionButtonStyle(
        isPrimary: false,
        textColor: isHovered ? Color.theme.danger : Color.theme.textMuted,
        background: isHovered ? Color.theme.tintRed : .clear
      )
    }
  }
}
