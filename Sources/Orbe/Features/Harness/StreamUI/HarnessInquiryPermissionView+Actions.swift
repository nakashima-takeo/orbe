import SwiftUI

struct HarnessInquiryPermissionActionsView: View {
  let inquiryId: String
  let options: [HarnessACPPermissionOption]
  let selectedButtonIndex: Int?
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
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
    WrapLayout(spacing: Theme.Space.note, lineSpacing: Theme.Space.note) {
      ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
        HarnessDockButton(
          title: option.name,
          role: role(of: option.kind),
          isKeyboardSelected: isDockActive && selectedButtonIndex == idx,
          isDisabled: isPolicyBusy
        ) {
          model.submitPermissionFromClick(inquiryId: inquiryId, optionId: option.optionId)
        }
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

  private func role(of kind: HarnessACPPermissionOptionKind) -> HarnessDockButton.Role {
    switch kind {
    case .allowOnce: .primary
    case .allowAlways, .unknown: .secondary
    case .rejectOnce, .rejectAlways: .reject
    }
  }
}
