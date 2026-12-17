import SwiftUI

/// 確認カードの許可型コンテンツ（diff/`text`/`rawInput` 確認材料・切り詰め通知・動的 `options` の 3 段ボタン・キー案内）。
struct HarnessInquiryPermissionView: View {
  let inquiryId: String
  let permission: HarnessPermissionInquiry
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  private static let optionButtonMaxWidth: CGFloat = 240

  @Environment(\.localization) private var localization
  @State private var hoveredOptionIndex: Int?
  @State private var isElevateHovered = false

  var body: some View {
    let draft = model.permissionDraft(for: inquiryId)
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      if hasMaterial {
        materialContainer(draft: draft)
      } else {
        let fullTitle = HarnessTextSanitizer.sanitizeApprovalSingleLine(
          permission.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
        if !fullTitle.isEmpty {
          Text(verbatim: fullTitle)
            .font(Font.theme.harnessInquiryBody)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      optionsFooter(draft: draft)
    }
  }

  private var visibleContent: [HarnessACPToolContent] {
    permission.content.filter { block in
      switch block {
      case .diff: true
      case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }
  }

  private var hasMaterial: Bool {
    !visibleContent.isEmpty || permission.contentTruncated
      || (permission.rawInput?.isEmpty == false)
  }

  private func materialContainer(
    draft: HarnessInquiryDockModel.PermissionInquiryDraft
  ) -> some View {
    let blocks = visibleContent
    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        ForEach(blocks.indices, id: \.self) { idx in
          contentBlockView(blocks[idx])
        }
        if permission.contentTruncated {
          truncationNotice
        }
        if let rawInput = permission.rawInput, !rawInput.isEmpty {
          rawInputSection(
            rawInput: rawInput, expanded: draft.isRawInputExpanded,
            alwaysExpanded: blocks.isEmpty)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: Theme.Layout.harnessInquiryMaterialMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private func contentBlockView(_ block: HarnessACPToolContent) -> some View {
    switch block {
    case .diff(let path, let oldText, let newText):
      HarnessDiffBlockView(
        path: path,
        result: model.cachedDiff(oldText: oldText, newText: newText),
        allowsEditorInspect: false,
        isTruncatedSource: permission.contentTruncated
      )
    case .text(let text):
      codeBlock(text)
    }
  }

  @ViewBuilder
  private func rawInputSection(rawInput: String, expanded: Bool, alwaysExpanded: Bool) -> some View
  {
    if alwaysExpanded {
      codeBlock(rawInput)
      if permission.rawInputTruncated {
        truncationNotice
      }
    } else {
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        Button {
          model.togglePermissionRawInput()
        } label: {
          HStack(spacing: Theme.Space.tick) {
            MarkGlyph(
              kind: expanded ? .chevronDown : .chevronRight,
              width: Theme.Layout.harnessLogChevronSize,
              color: Color.theme.textMuted
            )
            Text(
              localization.string(
                expanded ? .harnessInquiryHideRawInput : .harnessInquiryShowRawInput)
            )
            .font(Font.theme.harnessInquirySource)
            .foregroundStyle(Color.theme.textMuted)
          }
        }
        .buttonStyle(.plain)

        if expanded {
          codeBlock(rawInput)
          if permission.rawInputTruncated {
            truncationNotice
          }
        }
      }
    }
  }

  private func codeBlock(_ text: String) -> some View {
    Text(verbatim: text)
      .font(Font.theme.harnessInquiryCommand)
      .lineSpacing(
        Theme.Typography.harnessInquiryCommand.extraLeading(
          lineHeight: Theme.Typography.lineTerminal)
      )
      .foregroundStyle(Color.theme.textPrimary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Theme.Layout.harnessInquiryCmdPadX)
      .padding(.vertical, Theme.Layout.harnessInquiryCmdPadY)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.theme.harnessCodeBg)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCmdRadius))
  }

  private var truncationNotice: some View {
    Text(localization.string(.harnessInquiryTruncatedContent))
      .font(Font.theme.harnessInquirySource)
      .foregroundStyle(Color.theme.harnessTextSubtle)
  }

  @ViewBuilder
  private func optionsFooter(
    draft: HarnessInquiryDockModel.PermissionInquiryDraft
  ) -> some View {
    if permission.options.isEmpty {
      Text(localization.string(.harnessInquiryNoPermissionOptions))
        .font(Font.theme.harnessInquiryDescription)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
    } else {
      let isPolicyBusy = model.isApprovalPolicyBusy
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        HStack(alignment: .bottom, spacing: Theme.Space.step) {
          TaskPaletteWrapLayout(spacing: Theme.Space.note, lineSpacing: Theme.Space.note) {
            ForEach(permission.options.indices, id: \.self) { idx in
              permissionOptionButton(
                index: idx,
                option: permission.options[idx],
                isKeyboardSelected: draft.selectedButtonIndex == idx,
                isPolicyBusy: isPolicyBusy
              )
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Text(verbatim: keyHint)
            .font(Font.theme.harnessToolbarMono)
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .lineLimit(1)
            .fixedSize()
            .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        }
        if stream.isLive, stream.approvalPolicy != .never {
          elevateToNeverRow(isPolicyBusy: isPolicyBusy)
            .padding(.top, Theme.Space.tick)
        }
      }
    }
  }

  /// 右端のキー案内（数字キーの範囲・確定キー、複数問い合わせ時は巡回キー）。
  private var keyHint: String {
    let count = min(permission.options.count, 9)
    let range = count > 1 ? "1–\(count)" : "1"
    return model.inquiries.count > 1 ? "\(range) · ↵ · Tab" : "\(range) · ↵"
  }

  private func elevateToNeverRow(isPolicyBusy: Bool) -> some View {
    Button {
      model.elevateToNoConfirmationFromClick(inquiryId: inquiryId)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if isPolicyBusy {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
        } else {
          MarkGlyph(
            kind: .warning,
            width: Theme.Layout.harnessInquiryGlyphSize,
            color: Color.theme.danger
          )
        }
        Text(localization.string(.harnessInquiryElevateToNever))
          .font(Font.theme.harnessInquirySource)
          .foregroundStyle(Color.theme.danger)
          .lineLimit(1)
      }
      .padding(.horizontal, Theme.Space.step)
      .padding(.vertical, Theme.Space.tick)
      .background(
        isElevateHovered && !isPolicyBusy
          ? Color.theme.tintRed : Color.theme.harnessBannerDangerBg
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.sm)
          .stroke(Color.theme.danger.opacity(0.35), lineWidth: Theme.Stroke.hairline)
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
      .opacity(isPolicyBusy ? 0.72 : 1)
    }
    .buttonStyle(.plain)
    .disabled(isPolicyBusy)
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
    return Button {
      model.submitPermissionFromClick(inquiryId: inquiryId, optionId: option.optionId)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if index < 9 {
          Text(verbatim: "\(index + 1)")
            .font(Font.theme.harnessMeta)
            .foregroundStyle(style.indexColor)
            .fixedSize()
        }
        Text(verbatim: option.name)
          .font(style.isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
          .foregroundStyle(style.textColor)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .padding(.horizontal, Theme.Layout.harnessInquiryButtonPadX)
      .frame(height: Theme.Layout.harnessInquiryButtonHeight)
      .frame(maxWidth: Self.optionButtonMaxWidth)
      .background(style.background)
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
          .stroke(
            !isPolicyBusy && isKeyboardSelected ? Color.theme.accentFocus : style.border,
            lineWidth: !isPolicyBusy && isKeyboardSelected
              ? Theme.Stroke.focusRing : Theme.Stroke.hairline
          )
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isPolicyBusy)
    .help(option.name)
    .onHover {
      hoveredOptionIndex = $0 ? index : (hoveredOptionIndex == index ? nil : hoveredOptionIndex)
    }
  }
}

extension HarnessInquiryPermissionView {
  private struct OptionButtonStyle {
    let isPrimary: Bool
    let textColor: Color
    let indexColor: Color
    let background: Color
    let border: Color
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
        indexColor: Color.theme.harnessTextSubtle,
        background: Color.theme.bgSunken,
        border: Color.theme.surface1
      )
    }
    return switch kind {
    case .allowOnce:
      OptionButtonStyle(
        isPrimary: true,
        textColor: Color.theme.onAccent,
        indexColor: Color.theme.onAccent.opacity(0.75),
        background: isHovered ? Color.theme.accentBright : Color.theme.accentPrimary,
        border: .clear
      )
    case .allowAlways, .unknown:
      OptionButtonStyle(
        isPrimary: false,
        textColor: Color.theme.textPrimary,
        indexColor: Color.theme.harnessTextSubtle,
        background: Color.theme.surfaceInk.opacity(
          isHovered
            ? Theme.Opacity.harnessButtonSecondaryHover : Theme.Opacity.harnessButtonSecondary),
        border: .clear
      )
    case .rejectOnce, .rejectAlways:
      OptionButtonStyle(
        isPrimary: false,
        textColor: isHovered ? Color.theme.danger : Color.theme.textMuted,
        indexColor: isHovered ? Color.theme.danger.opacity(0.75) : Color.theme.harnessTextSubtle,
        background: isHovered ? Color.theme.tintRed : .clear,
        border: .clear
      )
    }
  }
}
