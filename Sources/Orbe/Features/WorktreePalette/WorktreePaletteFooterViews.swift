import SwiftUI

struct WorktreePaletteBusyLabel: View {
  let text: String

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      StatusGlyphView(kind: .working, size: 10)
      Text(text).foregroundStyle(Color.theme.textMuted)
    }
    .font(Font.theme.meta)
  }
}

struct WorktreePaletteLaunchLine: View {
  let target: String
  let preposition: L10nKey
  let agent: String
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    (Text("↵ ").foregroundStyle(Color.theme.textMuted)
      + fontResolver.text(target, base: Theme.Typography.meta)
      .foregroundStyle(Color.theme.textPrimary)
      + Text(" " + l10n.string(preposition) + " ").foregroundStyle(Color.theme.textMuted)
      + Text(agent).foregroundStyle(Color.theme.accentPrimary)
      + Text(" " + l10n.string(.worktreePaletteLaunchSuffix)).foregroundStyle(Color.theme.textMuted))
      .font(Font.theme.meta)
      .lineLimit(1)
      .truncationMode(.tail)
  }
}

struct WorktreePaletteFooter: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n

  private var showsTargets: Bool {
    model.mode == .clean ? model.clean.phase == .failed : model.source.failure == nil
  }

  var body: some View {
    content
      .lineLimit(1)
      .frame(minHeight: 17)
      .padding(.horizontal, model.subscreen == nil ? 14 : Theme.Space.bar)
      .padding(.vertical, Theme.Space.step)
  }

  @ViewBuilder private var content: some View {
    switch model.subscreen {
    case .refresh(let refresh):
      WorktreePaletteRefreshFooter(
        model: refresh, targetName: model.selectedTargetDisplayName(l10n: l10n))
    case .basePicker(let picker):
      WorktreeBasePickerFooter(model: picker)
    case nil:
      listAndCleanFooter
    }
  }

  private var listAndCleanFooter: some View {
    WorktreePaletteFooterLayout(spacing: 10) {
      if showsTargets {
        targets
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(width: Theme.Stroke.hairline, height: 14)
      }
      center
        .font(Font.theme.meta)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !model.isLocked {
        actionButton
        escape
          .layoutPriority(2)
      }
    }
  }

  private var targets: some View {
    HStack(spacing: 3) {
      Text(l10n.string(.worktreePaletteTargetLabel) + ":")
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.trailing, 3)
      ForEach(Array(model.targets.enumerated()), id: \.offset) { index, target in
        WorktreePaletteTargetButton(
          title: target.displayName(l10n: l10n), isDefault: target == model.defaultTarget,
          selected: index == model.selectedTargetIndex
        ) {
          model.focusList()
          model.chooseTarget(at: index)
        }
      }
      if !model.isLocked {
        Text("⇥")
          .font(Font.theme.sectionLabel)
          .foregroundStyle(Color.theme.textMuted)
          .padding(.leading, 3)
      }
    }
    .fixedSize()
  }

  @ViewBuilder private var center: some View {
    if model.isPreparing {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePalettePreparing))
    } else if model.isAwaitingRemoteBranches {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePaletteCheckingRemote))
    } else if model.isAwaitingItemBranch {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePaletteCheckingBranch))
    } else if let error = model.footerError(l10n) {
      Text(error).foregroundStyle(Color.theme.danger).help(error)
    } else if model.activePane == .rail {
      PaletteActionLine(
        key: nil, template: l10n.string(.worktreePaletteRailExec),
        slots: [.plain("↑↓"), .emphasis("→ / ↵")])
    } else if case .filter = model.activePane {
      PaletteActionLine(
        key: nil, template: l10n.string(.worktreePaletteFilterExec),
        slots: [.plain("←→"), .emphasis("space / ↵"), .plain("↓")])
    } else if model.mode == .clean {
      WorktreeCleanFooterCenter(model: model.clean)
    } else if case .unavailable(let reason)? = model.selectedItemPlan {
      Text(l10n.format(.worktreePaletteCannotOpen, reason.text(l10n, short: true)))
        .foregroundStyle(Color.theme.textMuted)
    } else if let item = model.selectedItem {
      let line = line(item)
      PaletteActionLine(key: "↵", template: line.template, slots: line.slots)
    } else if model.source.failure == nil {
      Text(l10n.string(.worktreePaletteNoCandidates)).foregroundStyle(Color.theme.textMuted)
    }
  }

  @ViewBuilder private var actionButton: some View {
    if model.mode == .clean {
      switch model.clean.phase {
      case .selecting:
        WorktreePaletteActionButton(
          key: model.activePane == .list && model.clean.canExecute ? "⌘↵" : nil,
          label: WorktreeCleanFooterCenter.executeLabel(model: model.clean, l10n: l10n),
          enabled: model.clean.canExecute
        ) {
          model.focusList()
          model.executeClean()
        }
        .layoutPriority(1)
      case .failed:
        WorktreePaletteActionButton(
          key: "↵", label: l10n.string(.worktreeCleanRetryAll), enabled: true
        ) {
          model.retryClean()
        }
        .layoutPriority(1)
      case .deleting:
        EmptyView()
      }
    } else if model.source.failure != nil {
      WorktreePaletteActionButton(
        key: "↵", label: l10n.string(.worktreePaletteHintRetry), enabled: true
      ) {
        model.focusList()
        model.retryOpening()
      }
      .layoutPriority(1)
    }
  }

  @ViewBuilder private var escape: some View {
    if model.mode == .clean, model.clean.phase == .deleting {
      WorktreeCleanCancelButton(state: model.clean.cancelState) {
        model.clean.cancelRun()
      }
    } else {
      PaletteKeyHint(key: "esc", label: l10n.string(.worktreePaletteHintClose))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
    }
  }

  private func line(_ item: WorktreePaletteItem) -> (
    template: String, slots: [PaletteActionLine.Slot]
  ) {
    let agent = PaletteActionLine.Slot.accent(model.selectedTargetDisplayName(l10n: l10n))
    let base = model.selectedBaseName
    switch item.kind {
    case .directory(let path):
      return (
        l10n.string(.worktreePaletteEnterOpen),
        [.emphasis((path as NSString).abbreviatingWithTildeInPath), agent]
      )
    case .main(let main):
      return (
        l10n.string(.worktreePaletteEnterMain),
        [.emphasis(main.branch ?? (main.path as NSString).lastPathComponent), agent]
      )
    case .quickCreate:
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterQuickCreate), [agent, .emphasis(base)])
    case .create(let name):
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterCreate), [.emphasis(name), agent, .emphasis(base)])
    case .branch(let branch):
      let key: L10nKey =
        switch branch.tier {
        case .unoccupied: .worktreePaletteEnterResume
        case .notCheckedOut: .worktreePaletteEnterCheckout
        case .occupied: .worktreePaletteEnterOpen
        }
      return (l10n.string(key), [.emphasis(branch.name), agent])
    case .issue(let issue):
      guard case .create(let name)? = model.selectedItemPlan else {
        let name = WorktreeBranchPlanner.issueBranchName(issue.number)
        return (l10n.string(.worktreePaletteEnterCheckout), [.emphasis(name), agent])
      }
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterCreate), [.emphasis(name), agent, .emphasis(base)])
    case .pullRequest(let pullRequest, _):
      return (
        l10n.string(.worktreePaletteEnterPullRequest),
        [
          .emphasis("#\(pullRequest.number)"), .plain(pullRequest.pullRequest?.headRefName ?? ""),
          agent,
        ]
      )
    }
  }
}

struct WorktreePaletteTargetButton: View {
  let title: String
  let isDefault: Bool
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if isDefault {
          Circle().fill(Color.theme.accentBright).frame(width: 4, height: 4)
        }
        Text(title)
          .font(Font.theme.paneRow)
          .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
      }
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(
        RoundedRectangle(cornerRadius: 5).fill(selected ? Color.theme.tintAccent : .clear)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(
            selected ? Color.theme.accentPrimary.opacity(0.45) : .clear,
            lineWidth: Theme.Stroke.hairline)
      )
      .contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(.plain)
    .focusable(false)
  }
}

private struct WorktreePaletteActionButton: View {
  let key: String?
  let label: String
  let enabled: Bool
  let action: () -> Void
  @State private var hovering = false

  private var isHovered: Bool { hovering && enabled }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      if let key {
        actionButton(key: key)
      }
      actionButton(key: nil)
      Color.clear.frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
    .font(Font.theme.meta)
    .onHover { hovering = $0 }
    .onChange(of: enabled) { if !enabled { hovering = false } }
  }

  private func actionButton(key: String?) -> some View {
    Button(action: action) {
      surface {
        HStack(spacing: 4) {
          if let key {
            Text(key)
              .foregroundStyle(Color.theme.accentBright)
          }
          Text(label)
            .foregroundStyle(enabled ? Color.theme.textPrimary : Color.theme.textMuted)
            .lineLimit(1)
        }
      }
      .contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .fixedSize()
    .focusable(false)
    .disabled(!enabled)
  }

  private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(RoundedRectangle(cornerRadius: 5).fill(fill))
      .overlay(
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline)
      )
      .opacity(enabled ? 1 : Theme.Opacity.disabled)
  }

  private var fill: Color {
    guard enabled else { return .clear }
    return isHovered ? Color.theme.accentPrimary.opacity(0.20) : Color.theme.tintAccent
  }

  private var borderColor: Color {
    guard enabled else { return Color.theme.surface1 }
    return Color.theme.accentPrimary.opacity(isHovered ? 0.85 : 0.55)
  }
}

private struct WorktreeCleanCancelButton: View {
  let state: CleanCancelState
  let action: () -> Void
  @Environment(\.localization) private var l10n
  @State private var hovering = false

  private var isEnabled: Bool { state == .available }
  private var isHovered: Bool { hovering && isEnabled }

  private var borderColor: Color {
    guard isEnabled else { return Color.theme.surface1 }
    return isHovered ? Color.theme.borderInk.opacity(0.35) : Color.theme.surface2
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Space.tick) {
        if isEnabled {
          Text("esc").foregroundStyle(Color.theme.textPrimary)
        }
        Text(l10n.string(state == .accepted ? .worktreeCleanCancelling : .worktreeCleanCancel))
          .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      }
      .font(Font.theme.meta)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(
        RoundedRectangle(cornerRadius: 5).fill(isHovered ? Color.theme.plainPillFill : .clear)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline)
      )
      .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
      .contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .focusable(false)
    .disabled(!isEnabled)
    .onHover { hovering = isEnabled && $0 }
    .onChange(of: isEnabled) { if !isEnabled { hovering = false } }
  }
}
