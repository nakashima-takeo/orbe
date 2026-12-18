import SwiftUI

/// 浮遊コンポーザーカード下部の枠なしゴーストツールバー。
/// 左はモデル・承認ポリシー・（複数時のみ）セッション、右は `Esc` 中断アーム案内・確認待ち中の予約入力トグル・
/// 単一アクションボタン（停止／送信。停止は初回接続中と確認待ちの間も出す）。幅が逼迫したときに譲るのはモデル名だけで、承認ポリシーと右端は潰さない。
struct HarnessComposerToolbar: View {
  let composer: HarnessComposerModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var hovered: Control?

  private enum Control: Hashable {
    case model
    case approvalPolicy
    case sessions
    case inquiryToggle
    case action
  }

  var body: some View {
    let isCompact = stream.hasActiveInquiry && !stream.showsComposerInput
    HStack(spacing: Theme.Space.step) {
      HStack(spacing: Theme.Layout.harnessComposerToolbarGap) {
        modelButton
        approvalPolicyButton
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(2)
        if stream.sessions.count > 1 {
          sessionsButton
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
      }
      Spacer(minLength: 0)
      trailingControls
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }
    .padding(
      .top,
      isCompact
        ? Theme.Layout.harnessComposerToolbarPadTopCompact
        : Theme.Layout.harnessComposerToolbarPadTop
    )
    .padding(.horizontal, Theme.Layout.harnessComposerToolbarPadX)
    .padding(.bottom, Theme.Layout.harnessComposerToolbarPadBottom)
  }

  // MARK: - 左側

  /// モデルボタンの表記。0 ターン目はドラフトの構成、それ以外は親セッションのモデル。
  private enum ModelButtonLabel {
    case pair(HarnessModelPairParts)
    case text(String)
  }

  private var modelLabel: ModelButtonLabel {
    let unset = localization.string(.harnessStatusModelUnset)
    if let draft = stream.draftPresentation {
      guard let kind = draft.kind else {
        return .text(localization.string(.harnessDraftNoAdapterLabel))
      }
      return .pair(.modelPair(kind: kind, model: draft.effectiveModel, unsetLabel: unset))
    }
    let root = stream.sessions.first { $0.id == stream.rootSessionId } ?? stream.sessions.first
    guard let root else { return .text("—") }
    return .pair(.modelPair(kind: root.kind, model: root.model, unsetLabel: unset))
  }

  private var modelButton: some View {
    let isHovered = stream.canCompose && hovered == .model
    let foreground = ghostForeground(isHovered: isHovered, base: Color.theme.textSecondary)
    return Button {
      stream.openModelPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        switch modelLabel {
        case .pair(let parts):
          HarnessModelPairView(
            parts: parts, font: Theme.Typography.harnessToolbarMono, modelColor: foreground,
            cliColor: Color.theme.harnessTextSubtle)
        case .text(let text):
          Text(verbatim: text)
            .font(Font.theme.harnessToolbarMono)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        if stream.isModelSwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveChipGlyphSize)
            .fixedSize()
          Text(localization.string(.harnessStatusModelSwitching))
            .font(Font.theme.harnessToolbar)
            .foregroundStyle(Color.theme.stateWorking)
            .fixedSize()
        }
        MarkGlyph(
          kind: .chevronDown,
          width: Theme.Layout.harnessComposerToolbarChevronSize,
          color: foreground
        )
        .fixedSize()
      }
      .foregroundStyle(foreground)
      .modifier(GhostButtonChrome(isHovered: isHovered, isOpen: stream.activePopoverKind == .model))
    }
    .buttonStyle(.plain)
    .disabled(!stream.canCompose)
    .harnessPopoverAnchor(.model, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .model : (hovered == .model ? nil : hovered) }
  }

  private var approvalPolicyButton: some View {
    let policy = stream.approvalPolicy
    let label = localization.string(policy.labelKey)
    let isNextTurnWarning = policy != .never && stream.hasUnappliedStrictApprovalDowngrade
    let isHovered = stream.canCompose && hovered == .approvalPolicy
    let button = Button {
      stream.openApprovalPolicyPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if isNextTurnWarning {
          HarnessToolbarAmberPill(
            text: localization.format(.harnessStatusApprovalNextTurn, label),
            isOpen: stream.activePopoverKind == .approvalPolicy
          )
          .opacity(isHovered ? Theme.Opacity.pressed : 1)
        } else {
          Group {
            if policy == .never {
              Text(verbatim: label)
                .font(Font.theme.harnessToolbarPill)
                .foregroundStyle(
                  stream.canCompose ? Color.theme.stateWaiting : Color.theme.harnessTextSubtle)
            } else {
              Text(verbatim: label)
                .font(Font.theme.harnessToolbarMono)
                .foregroundStyle(
                  ghostForeground(isHovered: isHovered, base: Color.theme.textMuted))
            }
          }
          .modifier(
            GhostButtonChrome(
              isHovered: isHovered, isOpen: stream.activePopoverKind == .approvalPolicy))
        }
        if stream.isApprovalPolicySwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveChipGlyphSize)
        }
      }
      .lineLimit(1)
      .opacity(stream.canCompose ? 1 : Theme.Opacity.dormant)
    }
    .buttonStyle(.plain)
    .disabled(!stream.canCompose)
    .harnessPopoverAnchor(.approvalPolicy, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .approvalPolicy : (hovered == .approvalPolicy ? nil : hovered) }

    return Group {
      if isNextTurnWarning {
        button.help(localization.string(.harnessStatusApprovalNextTurnHelp))
      } else {
        button
      }
    }
  }

  private var sessionsButton: some View {
    let isHovered = hovered == .sessions
    return Button {
      stream.openSessionsPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if !stream.workingSessionIds.isEmpty {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveChipGlyphSize)
        }
        Text(localization.format(.harnessStatusSessionCount, stream.sessions.count))
          .font(Font.theme.harnessToolbar)
      }
      .foregroundStyle(ghostForeground(isHovered: isHovered, base: Color.theme.textMuted))
      .modifier(
        GhostButtonChrome(isHovered: isHovered, isOpen: stream.activePopoverKind == .sessions))
    }
    .buttonStyle(.plain)
    .harnessPopoverAnchor(.sessions, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .sessions : (hovered == .sessions ? nil : hovered) }
  }

  // MARK: - 右側

  private var trailingControls: some View {
    HStack(spacing: Theme.Layout.harnessComposerToolbarGap) {
      if composer.isInterruptArmed {
        Text(localization.string(.harnessComposerInterruptArmHint))
          .font(Font.theme.harnessLiveDetailProse)
          .foregroundStyle(Color.theme.stateWaiting)
          .lineLimit(1)
          .padding(.trailing, Theme.Space.tick)
      }
      if stream.hasActiveInquiry {
        inquiryComposeToggle
      }
      if stream.canStop {
        stopButton
      } else {
        sendButton
      }
    }
  }

  private var inquiryComposeToggle: some View {
    let isExpanded = stream.isComposerExpandedDuringInquiry
    let isHovered = hovered == .inquiryToggle
    return Button {
      stream.setComposerExpandedDuringInquiry(!isExpanded, focus: !isExpanded)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if !isExpanded, !composer.draft.isEmpty {
          Circle()
            .fill(Color.theme.accentBright)
            .frame(
              width: Theme.Layout.harnessComposerDraftDotSize,
              height: Theme.Layout.harnessComposerDraftDotSize
            )
            .accessibilityLabel(localization.string(.harnessComposerDraftRetained))
        }
        Text(
          localization.string(
            isExpanded ? .harnessComposerCollapseInput : .harnessComposerExpandInput)
        )
        .font(Font.theme.harnessToolbar)
      }
      .foregroundStyle(
        isExpanded || isHovered ? Color.theme.textPrimary : Color.theme.textMuted
      )
      .modifier(GhostButtonChrome(isHovered: isHovered, isOpen: isExpanded))
    }
    .buttonStyle(.plain)
    .help(localization.string(.harnessComposerExpandInputHelp))
    .onHover { hovered = $0 ? .inquiryToggle : (hovered == .inquiryToggle ? nil : hovered) }
  }

  private var stopButton: some View {
    let isHovered = hovered == .action
    return Button {
      stream.interruptConversation()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerStopSquareRadius)
          .fill(Color.theme.danger)
          .frame(
            width: Theme.Layout.harnessComposerStopSquareSize,
            height: Theme.Layout.harnessComposerStopSquareSize
          )
        Text(localization.string(.harnessComposerStop))
          .font(Font.theme.harnessToolbarBadge)
          .foregroundStyle(Color.theme.danger)
      }
      .padding(.horizontal, Theme.Layout.harnessComposerStopPadX)
      .frame(height: Theme.Layout.harnessComposerActionButtonSize)
      .background(
        isHovered
          ? Color.theme.danger.opacity(Theme.Opacity.harnessStopHover) : Color.theme.tintRed
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius)
          .strokeBorder(
            Color.theme.danger.opacity(Theme.Opacity.harnessStopBorder),
            lineWidth: Theme.Stroke.hairline)
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(localization.string(.harnessComposerStopHelp))
    .onHover { hovered = $0 ? .action : (hovered == .action ? nil : hovered) }
  }

  private var sendButton: some View {
    let isReady = stream.canCompose && composer.hasSubmittableText
    let isHovered = isReady && hovered == .action
    return Button {
      stream.submitComposer()
    } label: {
      MarkGlyph(
        kind: .arrowUp,
        width: Theme.Layout.harnessLiveCapGlyphSize,
        color: isReady ? Color.theme.onAccent : Color.theme.harnessSendIdleFg
      )
      .frame(
        width: Theme.Layout.harnessComposerActionButtonSize,
        height: Theme.Layout.harnessComposerActionButtonSize
      )
      .background(
        isReady
          ? Color.theme.accentPrimary.opacity(isHovered ? Theme.Opacity.pressed : 1)
          : Color.theme.harnessSendIdleBg
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isReady)
    .help(localization.string(.harnessComposerSendHelp))
    .accessibilityLabel(localization.string(.harnessComposerSendHelp))
    .onHover { hovered = $0 ? .action : (hovered == .action ? nil : hovered) }
  }

  private func ghostForeground(isHovered: Bool, base: Color) -> Color {
    guard stream.canCompose else { return Color.theme.harnessTextSubtle }
    return isHovered ? Color.theme.textPrimary : base
  }
}

/// 枠なしゴーストボタンの地（素は透明、ホバーで `surfaceInk` 7%、開いている間は 10%）。
private struct GhostButtonChrome: ViewModifier {
  let isHovered: Bool
  var isOpen = false

  func body(content: Content) -> some View {
    let opacity: CGFloat =
      isOpen
      ? Theme.Opacity.harnessGhostOpen : (isHovered ? Theme.Opacity.harnessGhostHover : 0)
    content
      .padding(.horizontal, Theme.Layout.harnessComposerToolbarButtonPadX)
      .frame(height: Theme.Layout.harnessComposerToolbarButtonHeight)
      .background(Color.theme.surfaceInk.opacity(opacity))
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
      .contentShape(Rectangle())
  }
}

/// `Allow all` から引き下げた後も実効権限が `Allow all` のまま残るセッションがある間の、警告印付き次ターン反映ピル。
private struct HarnessToolbarAmberPill: View {
  let text: String
  /// 承認ポリシーポップオーバーを開いている間、ゴーストボタンと同じ開状態の面をピルの地に重ねる。
  let isOpen: Bool

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .warning, width: Theme.Layout.harnessLogGlyphSize, color: Color.theme.stateWaiting)
      Text(verbatim: text)
        .font(Font.theme.harnessToolbarPill)
        .foregroundStyle(Color.theme.stateWaiting)
    }
    .padding(.horizontal, Theme.Layout.harnessComposerToolbarButtonPadX)
    .frame(height: Theme.Layout.harnessComposerToolbarPillHeight)
    .background(Color.theme.surfaceInk.opacity(isOpen ? Theme.Opacity.harnessGhostOpen : 0))
    .background(Color.theme.harnessBannerWarningBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveChipRadius)
        .strokeBorder(
          Color.theme.stateWaiting.opacity(Theme.Opacity.harnessDangerWarningBorder),
          lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveChipRadius))
  }
}
