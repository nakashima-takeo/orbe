import SwiftUI

struct HarnessComposerToolbar: View {
  let composer: HarnessComposerModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var hovered: Control?

  private enum Control: Hashable {
    case model
    case effort
    case approvalPolicy
    case sessions
    case stash
  }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      HStack(spacing: Theme.Layout.harnessComposerToolbarGap) {
        modelButton
        if let effort = stream.displayedEffort {
          effortButton(effort)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        }
        approvalPolicyButton
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(2)
        if stream.sessions.count > 1 {
          sessionsButton
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        if !stream.displayedStashItems.isEmpty || stream.activePopoverKind == .stash {
          stashButton
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
      }
      Spacer(minLength: 0)
      trailingControls
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }
    .padding(.top, Theme.Layout.harnessComposerToolbarPadTop)
    .padding(.horizontal, Theme.Layout.harnessComposerToolbarPadX)
    .padding(.bottom, Theme.Layout.harnessComposerToolbarPadBottom)
  }

  private var showsEnabledControls: Bool { stream.canCompose || stream.asksTrust }

  private enum ModelButtonLabel {
    case pair(HarnessModelPairParts)
    case text(String)
  }

  private var modelLabel: ModelButtonLabel {
    let unset = localization.string(.harnessStatusModelUnset)
    if let draft = stream.draftPresentation {
      guard let kind = draft.activeKind else {
        return .text(localization.string(.harnessDraftNoAdapterLabel))
      }
      return .pair(.modelPair(kind: kind, model: draft.activeModel, unsetLabel: unset))
    }
    if let next = stream.displayedNextTurnModel?.selection {
      return .pair(.modelPair(kind: next.kind, model: next.modelId, unsetLabel: unset))
    }
    guard let root = stream.rootSummary else { return .text("—") }
    return .pair(.modelPair(kind: root.kind, model: root.model, unsetLabel: unset))
  }

  private var showsModelSwitching: Bool {
    stream.displayedNextTurnModel.map { $0.phase == .applying } ?? stream.isModelSwitching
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
        if stream.displayedNextTurnModel != nil, !showsModelSwitching {
          Text(verbatim: "· " + localization.string(.harnessStatusNextTurnMark))
            .font(Font.theme.harnessToolbarMono)
            .lineLimit(1)
            .fixedSize()
        }
        if showsModelSwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessComposerToolbarGlyphSize)
            .fixedSize()
          Text(localization.string(.harnessStatusModelSwitching))
            .font(Font.theme.harnessToolbar)
            .foregroundStyle(Color.theme.stateWorking)
            .fixedSize()
        }
        chevron(color: foreground)
      }
      .foregroundStyle(foreground)
      .modifier(
        HarnessToolbarGhostChrome(
          isHovered: isHovered, isOpen: stream.activePopoverKind == .model))
    }
    .buttonStyle(.plain)
    .disabled(!showsEnabledControls)
    .harnessPopoverAnchor(.model, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .model : (hovered == .model ? nil : hovered) }
  }

  private func effortButton(_ effort: HarnessEffortDisplay) -> some View {
    let isHovered = stream.canCompose && hovered == .effort
    let foreground = ghostForeground(isHovered: isHovered, base: Color.theme.textSecondary)
    return Button {
      stream.openEffortPalette()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        Text(verbatim: effort.label(localization))
          .font(Font.theme.harnessToolbarMono)
          .lineLimit(1)
        chevron(color: foreground)
      }
      .foregroundStyle(foreground)
      .modifier(
        HarnessToolbarGhostChrome(
          isHovered: isHovered, isOpen: stream.activePopoverKind == .effort))
    }
    .buttonStyle(.plain)
    .disabled(!showsEnabledControls)
    .harnessPopoverAnchor(.effort, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .effort : (hovered == .effort ? nil : hovered) }
  }

  private func chevron(color: Color) -> some View {
    MarkGlyph(
      kind: .chevronDown, width: Theme.Layout.harnessComposerToolbarChevronSize, color: color
    )
    .fixedSize()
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
            text: localization.format(.harnessStatusNextTurn, label),
            isOpen: stream.activePopoverKind == .approvalPolicy
          )
          .opacity(isHovered ? Theme.Opacity.pressed : 1)
        } else {
          Group {
            if policy == .never {
              Text(verbatim: label)
                .font(Font.theme.harnessToolbarPill)
                .foregroundStyle(
                  showsEnabledControls ? Color.theme.stateWaiting : Color.theme.harnessTextSubtle)
            } else {
              Text(verbatim: label)
                .font(Font.theme.harnessToolbarMono)
                .foregroundStyle(
                  ghostForeground(isHovered: isHovered, base: Color.theme.textMuted))
            }
          }
          .modifier(
            HarnessToolbarGhostChrome(
              isHovered: isHovered, isOpen: stream.activePopoverKind == .approvalPolicy))
        }
        if stream.isApprovalPolicySwitching {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessComposerToolbarGlyphSize)
        }
      }
      .lineLimit(1)
      .opacity(showsEnabledControls ? 1 : Theme.Opacity.dormant)
    }
    .buttonStyle(.plain)
    .disabled(!showsEnabledControls)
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
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessComposerToolbarGlyphSize)
        }
        Text(localization.format(.harnessStatusSessionCount, stream.sessions.count))
          .font(Font.theme.harnessToolbar)
      }
      .foregroundStyle(ghostForeground(isHovered: isHovered, base: Color.theme.textMuted))
      .modifier(
        HarnessToolbarGhostChrome(
          isHovered: isHovered, isOpen: stream.activePopoverKind == .sessions))
    }
    .buttonStyle(.plain)
    .harnessPopoverAnchor(.sessions, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .sessions : (hovered == .sessions ? nil : hovered) }
  }

  private var stashButton: some View {
    let isHovered = hovered == .stash
    let isOpen = stream.activePopoverKind == .stash
    let foreground = isHovered || isOpen ? Color.theme.textPrimary : Color.theme.textMuted
    return Button {
      stream.openStashPopover()
    } label: {
      HStack(spacing: Theme.Layout.harnessStashButtonGap) {
        MarkGlyph(kind: .stash, width: Theme.Layout.harnessStashToolbarGlyph, color: foreground)
        Text(localization.format(.harnessStashCount, stream.displayedStashItems.count))
          .font(Font.theme.harnessToolbar)
      }
      .foregroundStyle(foreground)
      .modifier(HarnessToolbarGhostChrome(isHovered: isHovered, isOpen: isOpen))
    }
    .buttonStyle(.plain)
    .help(
      localization.string(
        stream.canStashComposer ? .harnessStashOpenHelp : .harnessStashOpenShortcutHelp)
    )
    .harnessPopoverAnchor(.stash, in: stream.popoverAnchorHost)
    .onHover { hovered = $0 ? .stash : (hovered == .stash ? nil : hovered) }
  }

  private var trailingControls: some View {
    HStack(spacing: Theme.Layout.harnessComposerToolbarGap) {
      if let operation = composer.armedEscape {
        Text(localization.string(operation.hintKey))
          .font(Font.theme.harnessToolbar)
          .foregroundStyle(Color.theme.stateWaiting)
          .lineLimit(1)
          .padding(.trailing, Theme.Space.tick)
      }
      if stream.canStashComposer {
        HarnessStashSaveButton { stream.stashComposer() }
      }
      HarnessComposerActionButton(composer: composer, stream: stream)
    }
  }

  private func ghostForeground(isHovered: Bool, base: Color) -> Color {
    guard showsEnabledControls else { return Color.theme.harnessTextSubtle }
    return isHovered ? Color.theme.textPrimary : base
  }
}

extension HarnessComposerModel.EscapeOperation {
  fileprivate var hintKey: L10nKey {
    switch self {
    case .interrupt: .harnessComposerInterruptArmHint
    case .rewind: .harnessComposerRewindArmHint
    }
  }
}
