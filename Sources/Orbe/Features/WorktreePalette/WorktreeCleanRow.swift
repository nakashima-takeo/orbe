import SwiftUI

extension CleanTone {
  var foreground: Color {
    switch self {
    case .loss: return Color.theme.stateWaiting
    case .safe: return Color.theme.success
    case .neutral: return Color.theme.textMuted
    case .danger: return Color.theme.danger
    case .status: return Color.theme.stateWorking
    }
  }

  var fill: Color {
    switch self {
    case .loss: return Color.theme.tintWaiting
    case .safe: return Color.theme.tintSuccess
    case .neutral: return Color.theme.plainPillFill
    case .danger: return Color.theme.tintRed
    case .status: return .clear
    }
  }
}

struct WorktreeCleanRow: View {
  @Bindable var model: WorktreeCleanModel
  let row: CleanRow
  var listFocused = true
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  private var inUse: Bool { row.group == .inUse }
  private var pending: Bool { !inUse && !row.isReady }
  private var cursor: Bool { model.cursorRow?.id == row.id }
  private var deletesBranch: Bool { model.showsBranchDeletion(row) }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if inUse {
        Color.clear.frame(width: 13, height: 13)
      } else if pending {
        StatusGlyphView(kind: .working, size: 10).frame(width: 13, height: 13)
      } else {
        CleanCheckbox(isOn: model.isChecked(row))
      }
      fontResolver.text(row.name, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(cursor ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(2)
      HStack(spacing: Theme.Space.note) {
        fontResolver.text(row.meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(deletesBranch ? CleanTone.loss.foreground : Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
        if deletesBranch {
          Text(l10n.string(.worktreeCleanAlsoDeleteBranch))
            .font(Font.theme.sectionLabel)
            .foregroundStyle(CleanTone.loss.foreground)
            .lineLimit(1)
            .fixedSize()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 5) {
        ForEach(row.chips) { WorktreeCleanChip(chip: $0) }
      }
      .layoutPriority(1)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(fill)
    )
    .opacity(inUse ? 0.45 : 1)
    .contentShape(Rectangle())
    .onTapGesture { if !inUse && !pending { model.toggle(at: row.id) } }
    .id(row.id)
  }

  private var fill: Color {
    guard cursor else { return .clear }
    return listFocused ? Color.theme.selectionFill : Color.theme.plainPillFill
  }
}

struct WorktreeCleanRunRow: View {
  let request: CleanDeleteRequest
  let state: CleanRunState
  let cursor: Bool
  let showsActions: Bool
  var onSelect: () -> Void = {}
  var onRetry: () -> Void = {}
  var onOpen: () -> Void = {}
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  private var failure: CleanFailure? {
    if case .failed(let failure) = state { return failure }
    return nil
  }
  private var isRunning: Bool { state == .running }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      main
      if failure != nil { subline }
    }
    .contentShape(Rectangle())
    .onTapGesture { if failure != nil, showsActions { onSelect() } }
    .id(request.path)
  }

  private var main: some View {
    HStack(spacing: Theme.Space.step) {
      glyph
      fontResolver.text(
        (request.path as NSString).lastPathComponent, base: Theme.Typography.workspaceName
      )
      .font(Font.theme.workspaceName)
      .foregroundStyle(
        failure != nil || isRunning ? Color.theme.textPrimary : Color.theme.textSecondary
      )
      .lineLimit(1)
      .truncationMode(.tail)
      .layoutPriority(1)
      Text(message)
        .font(Font.theme.meta)
        .foregroundStyle(failure != nil ? CleanTone.danger.foreground : Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CleanRowShape(topOnly: failure != nil).fill(rowFill))
    .opacity(isSpent ? 0.5 : 1)
  }

  private var isSpent: Bool { state == .pending || state == .skipped }

  private var rowFill: Color {
    if failure != nil { return CleanTone.danger.fill }
    return isRunning ? Color.theme.selectionFill : .clear
  }

  private var subline: some View {
    HStack(spacing: Theme.Space.step + Theme.Space.hair) {
      if let log = failure?.log, !log.isEmpty {
        Text(log)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if showsActions {
        CleanCapsuleButton(
          text: l10n.string(.worktreeCleanRetry), active: true, dimmed: !cursor, action: onRetry)
        if failure?.step != .branch {
          let label = l10n.string(.worktreeCleanOpenTab)
          CleanCapsuleButton(
            text: cursor ? "o \(label)" : label, active: false, dimmed: !cursor,
            action: onOpen)
        }
      }
    }
    .font(Font.theme.meta)
    .padding(.top, Theme.Space.hair)
    .padding(.leading, 31)
    .padding(.trailing, 10)
    .padding(.bottom, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CleanRowShape(bottomOnly: true).fill(CleanTone.danger.fill))
  }

  @ViewBuilder private var glyph: some View {
    switch state {
    case .done:
      Text("✓")
        .font(Font.theme.chrome)
        .foregroundStyle(Color.theme.success)
        .frame(width: 13)
    case .failed:
      Text("✕")
        .font(Font.theme.chrome)
        .foregroundStyle(CleanTone.danger.foreground)
        .frame(width: 13)
    case .running:
      StatusGlyphView(kind: .working, size: 10).frame(width: 13)
    case .pending, .skipped:
      CleanCheckbox(isOn: true)
    }
  }

  private var message: String {
    switch state {
    case .pending:
      return l10n.string(
        request.deleteBranch && request.branch != nil
          ? .worktreeCleanRowPendingWithBranch : .worktreeCleanRowPending)
    case .skipped:
      return l10n.string(.worktreeCleanRowSkipped)
    case .running:
      return l10n.string(.worktreeCleanRowRunning)
    case .done(let branch, let pruned):
      guard let branch else {
        return l10n.string(pruned ? .worktreeCleanRowPruned : .worktreeCleanRowRemoved)
      }
      return l10n.format(
        pruned ? .worktreeCleanRowPrunedWithBranch : .worktreeCleanRowRemovedWithBranch, branch)
    case .failed(let failure):
      switch failure.step {
      case .dirty: return l10n.string(.worktreeCleanFailedDirty)
      case .operationInProgress: return l10n.string(.worktreeCleanFailedOperation)
      case .submoduleCommits(let count?):
        return l10n.plural(
          count, one: .worktreeCleanFailedSubmoduleCommitsOne,
          other: .worktreeCleanFailedSubmoduleCommitsOther)
      case .submoduleCommits(nil): return l10n.string(.worktreeCleanFailedSubmoduleUnverified)
      case .unreferencedCommits(let count?):
        return l10n.plural(
          count, one: .worktreeCleanFailedOwnCommitsOne, other: .worktreeCleanFailedOwnCommitsOther)
      case .unreferencedCommits(nil): return l10n.string(.worktreeCleanFailedOwnCommitsUnverified)
      case .innerWorktrees(let count?):
        return l10n.plural(
          count, one: .worktreeCleanFailedInnerWorktreesOne,
          other: .worktreeCleanFailedInnerWorktreesOther)
      case .innerWorktrees(nil): return l10n.string(.worktreeCleanFailedInnerUnverified)
      case .innerDirty: return l10n.string(.worktreeCleanFailedInnerDirty)
      case .inUse(.tab): return l10n.string(.worktreeCleanFailedTabOpen)
      case .inUse(.unsavedDocument): return l10n.string(.worktreeCleanFailedUnsavedDocument)
      case .inUse(.job): return l10n.string(.worktreeCleanFailedUsedByJob)
      case .worktree: return l10n.string(.worktreeCleanFailedWorktree)
      case .branch: return l10n.string(.worktreeCleanFailedBranch)
      }
    }
  }
}

struct CleanCapsule: View {
  let text: String
  let active: Bool
  var hovering = false

  var body: some View {
    Text(text)
      .foregroundStyle(foreground)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 10)
      .padding(.vertical, Theme.Space.hair)
      .background(Capsule().fill(fill))
      .overlay(Capsule().strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline))
  }

  private var foreground: Color {
    if hovering { return Color.theme.textPrimary }
    return active ? Color.theme.accentBright : Color.theme.textMuted
  }

  private var fill: Color {
    if active { return Color.theme.accentPrimary.opacity(hovering ? 0.24 : 0.16) }
    return hovering ? Color.theme.plainPillFill : .clear
  }

  private var borderColor: Color {
    if active { return hovering ? Color.theme.accentPrimary.opacity(0.55) : .clear }
    return Color.theme.borderInk.opacity(hovering ? 0.35 : 0.2)
  }
}

struct CleanCapsuleButton: View {
  let text: String
  let active: Bool
  var dimmed = false
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      CleanCapsule(text: text, active: active, hovering: hovering)
        .contentShape(Capsule())
    }
    .opacity(dimmed && !hovering ? Theme.Opacity.disabled : 1)
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .focusable(false)
    .onHover { hovering = $0 }
  }
}

struct WorktreeCleanPressedButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? Theme.Opacity.pressed : 1)
  }
}

struct CleanCheckbox: View {
  let isOn: Bool

  var body: some View {
    if isOn {
      RoundedRectangle(cornerRadius: 3.5)
        .fill(Color.theme.accentPrimary)
        .frame(width: 13, height: 13)
        .overlay(
          Text("✓")
            .font(Font.theme.paneSegment)
            .foregroundStyle(Color.theme.accentCheckStroke))
    } else {
      RoundedRectangle(cornerRadius: 3.5)
        .strokeBorder(Color.theme.borderInk.opacity(0.35), lineWidth: Theme.Stroke.hairline)
        .frame(width: 13, height: 13)
    }
  }
}

struct CleanRowShape: Shape {
  var topOnly = false
  var bottomOnly = false

  func path(in rect: CGRect) -> Path {
    let radius = Theme.Radius.row
    return UnevenRoundedRectangle(
      topLeadingRadius: bottomOnly ? 0 : radius,
      bottomLeadingRadius: topOnly ? 0 : radius,
      bottomTrailingRadius: topOnly ? 0 : radius,
      topTrailingRadius: bottomOnly ? 0 : radius
    ).path(in: rect)
  }
}
