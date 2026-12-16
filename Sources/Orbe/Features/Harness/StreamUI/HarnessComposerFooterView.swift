import SwiftUI

/// ハーネス画面下段フッター（送信待ち帯・`/` 補完浮遊ポップアップ・自動伸縮入力欄・停止ボタン・1 行ステータス行）。
struct HarnessComposerFooterView: View {
  let model: HarnessComposerModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var isStopHovered = false
  @State private var isModelHovered = false
  @State private var isApprovalPolicyHovered = false
  @State private var isSessionsHovered = false
  @State private var isWaitingHovered = false

  private static let composerMetrics = MessageTextView.Metrics(
    font: Theme.Typography.harnessComposerInput,
    height: Theme.Layout.harnessComposerLineHeight,
    lineHeight: Theme.Layout.harnessComposerLineHeight,
    leading: 0,
    trailing: 0
  )

  var body: some View {
    if case .stream = stream.screenMode {
      VStack(alignment: .leading, spacing: 0) {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
        VStack(alignment: .leading, spacing: 0) {
          if stream.isLive, !stream.queuedHumanInputs.isEmpty {
            queuedInputsBand(stream.queuedHumanInputs)
          }
          promptRow
          statusLine
        }
        .padding(.top, Theme.Layout.harnessComposerPadTop)
        .padding(.bottom, Theme.Layout.harnessComposerPadBottom)
      }
      .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
      .overlay(alignment: .top) {
        if showsSlashPopup {
          Color.clear
            .frame(height: 0)
            .overlay(alignment: .bottom) {
              HarnessSlashPopupView(model: model)
                .padding(.bottom, Theme.Space.note)
            }
        }
      }
      .padding(.horizontal, Theme.Layout.harnessStreamPadX)
      .frame(maxWidth: .infinity)
    }
  }

  private var showsSlashPopup: Bool {
    stream.isLive && model.isSlashPopupOpen && stream.focusCoordinator.activeFocus == .composer
  }

  private func queuedInputsBand(_ inputs: [String]) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      Text(localization.format(.harnessComposerQueuedHeader, inputs.count))
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textMuted)
      ForEach(inputs.prefix(2).indices, id: \.self) { index in
        fontResolver.text(
          HarnessTextSanitizer.sanitizeTitle(
            inputs[index], limit: HarnessTextSanitizer.defaultTitleLimit),
          base: Theme.Typography.harnessInquiryDescription
        )
        .font(Font.theme.harnessInquiryDescription)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      }
      if inputs.count > 2 {
        Text(localization.format(.harnessComposerQueuedMore, inputs.count - 2))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessComposerQueuedPadX)
    .padding(.vertical, Theme.Layout.harnessComposerQueuedPadY)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.harnessCodeBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
        .stroke(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
    .padding(.bottom, Theme.Space.step)
  }

  private var promptRow: some View {
    HStack(alignment: .top, spacing: Theme.Space.beat) {
      Text(verbatim: "❯")
        .font(Font.theme.harnessUserPrompt)
        .foregroundStyle(stream.isLive ? Color.theme.accentBright : Color.theme.textMuted)
        .frame(height: Theme.Layout.harnessComposerLineHeight, alignment: .center)
        .fixedSize()

      HarnessComposerTextField(
        text: model.draft,
        programmaticSerial: model.programmaticTextSerial,
        discardUndo: model.programmaticDiscardUndo,
        placeholder: localization.string(
          stream.isLive ? .harnessComposerPlaceholderLive : .harnessComposerPlaceholderOffline),
        isEditable: stream.isLive,
        maxLines: 6,
        metrics: Self.composerMetrics,
        focusCoordinator: stream.focusCoordinator,
        focusSlot: .composer,
        onWindowAttached: { _ in stream.handleComposerTextViewAttached() },
        onUserTextChange: { model.updateDraftFromUser($0) },
        onCompositionChange: { model.setComposing($0) },
        onCommit: { stream.handleComposerCommit() },
        onKeyCommand: { command in stream.handleComposerMoveCommand(command) }
      )
      .frame(maxWidth: .infinity, alignment: .leading)

      if stream.isLive, stream.hasRunningTurn || !stream.inquiries.isEmpty {
        interruptControls
      }
    }
  }

  private var interruptControls: some View {
    HStack(spacing: Theme.Space.step) {
      if model.isInterruptArmed {
        Text(localization.string(.harnessComposerInterruptArmHint))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.stateWaiting)
          .lineLimit(1)
          .fixedSize()
      }
      Button {
        stream.interruptConversation()
      } label: {
        HStack(spacing: Theme.Space.tick) {
          RoundedRectangle(cornerRadius: Theme.Layout.harnessStopSquareRadius)
            .fill(isStopHovered ? Color.theme.danger : Color.theme.textMuted)
            .frame(
              width: Theme.Layout.harnessStopSquareSize,
              height: Theme.Layout.harnessStopSquareSize
            )
          Text(localization.string(.harnessComposerStop))
            .font(Font.theme.harnessMeta)
            .foregroundStyle(isStopHovered ? Color.theme.danger : Color.theme.textMuted)
        }
        .padding(.horizontal, Theme.Space.step)
        .frame(height: Theme.Layout.harnessComposerLineHeight)
        .background(isStopHovered ? Color.theme.tintRed : Color.theme.bgSunken)
        .overlay(
          RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
            .stroke(
              isStopHovered ? Color.theme.danger.opacity(0.4) : Color.theme.surface1,
              lineWidth: Theme.Stroke.hairline
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
      }
      .buttonStyle(.plain)
      .onHover { isStopHovered = $0 }
      .fixedSize()
    }
  }
}

extension HarnessComposerFooterView {
  private var statusLine: some View {
    HStack(spacing: Theme.Space.beat) {
      modelStatusButton
      separator
      approvalPolicyStatusButton
      separator
      sessionsStatusButton
      if !stream.inquiries.isEmpty {
        separator
        waitingStatusButton
      }
      Spacer(minLength: 0)
    }
    .padding(.top, Theme.Layout.harnessComposerStatusGapTop)
  }

  private var modelStatusButton: some View {
    let root = stream.sessions.first { $0.id == stream.rootSessionId } ?? stream.sessions.first
    let kindText = root?.kind.rawValue ?? "—"
    let modelText = root?.model ?? localization.string(.harnessStatusModelUnset)
    return Button {
      stream.openModelPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        Text(verbatim: "\(kindText) / \(modelText)")
          .font(Font.theme.harnessStatusLine)
          .foregroundStyle(
            stream.isLive
              ? (isModelHovered ? Color.theme.textPrimary : Color.theme.textMuted)
              : Color.theme.harnessTextSubtle
          )
        if stream.isModelSwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
          Text(localization.string(.harnessStatusModelSwitching))
            .font(Font.theme.harnessStatusLine)
            .foregroundStyle(Color.theme.stateWorking)
        }
      }
      .lineLimit(1)
    }
    .buttonStyle(.plain)
    .disabled(!stream.isLive)
    .onHover { isModelHovered = $0 }
  }

  private var approvalPolicyStatusButton: some View {
    let policy = stream.approvalPolicy
    let label = localization.string(policy.labelKey)
    let isNextTurnWarning = policy != .never && stream.hasUnappliedStrictApprovalDowngrade
    let button = Button {
      stream.openApprovalPolicyPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if policy == .never {
          approvalPolicyPill(
            text: label,
            foreground: Color.theme.danger,
            background: stream.isLive && isApprovalPolicyHovered
              ? Color.theme.tintRed : Color.theme.harnessBannerDangerBg,
            border: Color.theme.danger.opacity(0.35)
          )
        } else if isNextTurnWarning {
          approvalPolicyPill(
            text: localization.format(.harnessStatusApprovalNextTurn, label),
            foreground: Color.theme.stateWaiting,
            background: Color.theme.harnessBannerWarningBg,
            border: Color.theme.stateWaiting.opacity(0.45)
          )
          .opacity(stream.isLive && isApprovalPolicyHovered ? Theme.Opacity.pressed : 1)
        } else {
          Text(verbatim: label)
            .font(Font.theme.harnessStatusLine)
            .foregroundStyle(
              stream.isLive
                ? (isApprovalPolicyHovered ? Color.theme.textPrimary : Color.theme.textMuted)
                : Color.theme.harnessTextSubtle
            )
        }
        if stream.isApprovalPolicySwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
        }
      }
      .lineLimit(1)
    }
    .buttonStyle(.plain)
    .disabled(!stream.isLive)
    .onHover { isApprovalPolicyHovered = $0 }

    return Group {
      if isNextTurnWarning {
        button.help(localization.string(.harnessStatusApprovalNextTurnHelp))
      } else {
        button
      }
    }
  }

  private func approvalPolicyPill(
    text: String,
    foreground: Color,
    background: Color,
    border: Color
  ) -> some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .warning,
        width: Theme.Layout.harnessInquiryGlyphSize,
        color: foreground
      )
      Text(verbatim: text)
        .font(Font.theme.harnessStatusLine)
        .foregroundStyle(foreground)
    }
    .padding(.horizontal, Theme.Space.note)
    .padding(.vertical, Theme.Space.hair)
    .background(background)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .stroke(border, lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    .opacity(stream.isLive ? 1 : Theme.Opacity.dormant)
  }

  private var sessionsStatusButton: some View {
    Button {
      stream.openSessionsPalette()
    } label: {
      Text(verbatim: sessionsStatusLabel)
        .font(Font.theme.harnessStatusLine)
        .foregroundStyle(
          !stream.sessions.isEmpty
            ? (isSessionsHovered ? Color.theme.textPrimary : Color.theme.textMuted)
            : Color.theme.harnessTextSubtle
        )
        .lineLimit(1)
    }
    .buttonStyle(.plain)
    .disabled(stream.sessions.isEmpty)
    .onHover { isSessionsHovered = $0 }
  }

  private var waitingStatusButton: some View {
    Button {
      stream.focusInquiryDock()
    } label: {
      Text(localization.format(.harnessStatusWaitingCount, stream.inquiries.count))
        .font(Font.theme.harnessStatusLine)
        .foregroundStyle(Color.theme.stateWaiting)
        .opacity(isWaitingHovered ? Theme.Opacity.pressed : 1)
        .lineLimit(1)
    }
    .buttonStyle(.plain)
    .onHover { isWaitingHovered = $0 }
  }

  private var separator: some View {
    Text(verbatim: "·")
      .font(Font.theme.harnessStatusLine)
      .foregroundStyle(Color.theme.harnessLogGuide)
  }

  private var sessionsStatusLabel: String {
    let total = stream.sessions.count
    let runningIds = stream.sessions.compactMap { session -> String? in
      switch session.state {
      case .working, .connecting, .permission:
        session.id
      default:
        nil
      }
    }
    if runningIds.isEmpty {
      return total == 1
        ? localization.string(.harnessStatusSessionCountOne)
        : localization.format(.harnessStatusSessionCount, total)
    }
    let summary: String
    if runningIds.count > 3 {
      let head = runningIds.prefix(3).joined(separator: ", ")
      summary = localization.format(.harnessStatusSessionRunningMore, head, runningIds.count - 3)
    } else {
      summary = runningIds.joined(separator: ", ")
    }
    return total == 1
      ? localization.format(.harnessStatusSessionRunningOne, summary)
      : localization.format(.harnessStatusSessionRunning, total, summary)
  }
}
