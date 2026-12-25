import SwiftUI

struct HarnessAdapterListRowView: View {
  let kind: HarnessAgentKind
  let status: HarnessAdapterStatus
  let workspaceHasOverride: Bool
  let coordinator: HarnessAdapterCoordinator
  @Environment(\.localization) private var l10n

  private var isActive: Bool {
    coordinator.isOperationActive(for: kind)
  }

  private var isCancelling: Bool {
    coordinator.cancellingKinds.contains(kind)
  }

  private var hasErrorState: Bool {
    coordinator.errorByKind[kind] != nil
      || (status.resolutionError.map { !$0.isMissingAdapter } ?? false)
  }

  private var subtitleText: String {
    if isActive {
      if isCancelling { return l10n.string(.harnessAdapterCancelling) }
      return HarnessAdapterPresentation.progressText(
        for: coordinator.progressByKind[kind]?.phase, l10n: l10n)
    }
    return HarnessAdapterPresentation.sourceSummary(
      status: status, workspaceHasOverride: workspaceHasOverride, l10n: l10n)
  }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      leadingGlyph
        .frame(width: 12, height: 12)

      Text(kind.rawValue)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(2)

      Text(subtitleText)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)

      Spacer(minLength: 0)

      trailingBadge

      Text("›")
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  @ViewBuilder private var leadingGlyph: some View {
    if isActive {
      StatusGlyphView(kind: .working, size: 12)
    } else if hasErrorState {
      MarkGlyph(kind: .errorCircle, width: 11, color: Color.theme.danger)
    } else if status.isAvailable {
      MarkGlyph(kind: .success, width: 11, color: Color.theme.success)
    } else {
      MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
    }
  }

  @ViewBuilder private var trailingBadge: some View {
    if isActive {
      EmptyView()
    } else if hasErrorState {
      badge(
        l10n.string(.harnessAdapterBadgeCheck),
        foreground: Color.theme.danger,
        background: Color.theme.tintRed)
    } else if case .updateAvailable(_, let latest) = status.updateState {
      badge(
        l10n.format(.harnessAdapterBadgeUpdate, latest.description),
        foreground: Color.theme.accentBright,
        background: Color.theme.tintAccent)
    } else if case .upToDate = status.updateState {
      badge(
        l10n.string(.harnessAdapterBadgeUpToDate),
        foreground: Color.theme.textMuted,
        background: Color.theme.smallPillFill)
    } else if !status.isAvailable {
      badge(
        l10n.string(.harnessAdapterBadgeMissing),
        foreground: Color.theme.stateWaiting,
        background: Color.theme.tintWaiting)
    }
  }

  private func badge(_ text: String, foreground: Color, background: Color) -> some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(foreground)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(background))
      .fixedSize()
  }
}

struct HarnessAdapterRegistryCheckRow: View {
  let coordinator: HarnessAdapterCoordinator
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if coordinator.isFetchingRegistry {
        StatusGlyphView(kind: .working, size: 10)
        Text(
          l10n.string(
            coordinator.isCancellingRegistryFetch
              ? .harnessAdapterCancelling
              : .harnessAdapterRegChecking)
        )
        .font(Font.theme.caption)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        Spacer(minLength: 0)
      } else if let fetchedAt = coordinator.registrySnapshot?.fetchedAt {
        Text(l10n.string(.harnessAdapterRegRecheck))
          .font(Font.theme.caption)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
        Spacer(minLength: 0)
        Text(UpdateLastCheckText.string(fetchedAt, l10n))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
      } else {
        Text(l10n.string(.harnessAdapterRegCheck))
          .font(Font.theme.caption)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
        Spacer(minLength: 0)
        Text(l10n.string(.harnessAdapterRegCheckDetail))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, Theme.Space.step - 1)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .strokeBorder(Color.theme.surface2, lineWidth: Theme.Stroke.hairline))
  }
}

struct HarnessAdapterProgressCancelRow: View {
  let coordinator: HarnessAdapterCoordinator
  let kind: HarnessAgentKind
  @Environment(\.localization) private var l10n

  private var phase: HarnessAdapterProgress.Phase? {
    coordinator.progressByKind[kind]?.phase
  }

  private var isCancelling: Bool {
    coordinator.cancellingKinds.contains(kind)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        StatusGlyphView(kind: .working, size: 12)
        Text(HarnessAdapterPresentation.progressText(for: phase, l10n: l10n))
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 0)
        Text(
          l10n.string(isCancelling ? .harnessAdapterCancelling : .harnessAdapterActionCancel)
        )
        .font(Font.theme.meta)
        .foregroundStyle(isCancelling ? Color.theme.textMuted : Color.theme.danger)
        .padding(.horizontal, Theme.Space.note)
        .padding(.vertical, Theme.Space.hair)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm)
            .fill(isCancelling ? Color.theme.smallPillFill : Color.theme.tintRed)
        )
        .fixedSize()
      }

      HarnessAdapterProgressBar(
        fraction: HarnessAdapterPresentation.progressFraction(for: phase))
    }
    .padding(.vertical, Theme.Space.hair)
  }
}

struct HarnessAdapterProgressBar: View {
  let fraction: Double?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geo in
      let width = max(0, geo.size.width)
      ZStack(alignment: .leading) {
        Capsule().fill(Color.theme.surface2)
        if let fraction {
          Capsule()
            .fill(Color.theme.stateWorking)
            .frame(width: width * min(1, max(0, fraction)))
        } else {
          indeterminateFill(trackWidth: width)
        }
      }
      .clipShape(Capsule())
    }
    .frame(height: 4)
  }

  @ViewBuilder private func indeterminateFill(trackWidth: CGFloat) -> some View {
    let segmentWidth = max(24, trackWidth * 0.34)
    let travel = max(0, trackWidth - segmentWidth)
    if reduceMotion {
      Capsule()
        .fill(Color.theme.stateWorking)
        .frame(width: segmentWidth)
        .offset(x: travel * 0.5)
    } else {
      TimelineView(.animation) { context in
        let period = 1.4
        let raw =
          context.date.timeIntervalSinceReferenceDate
          .truncatingRemainder(dividingBy: period) / period
        let phase = (1 - cos(raw * 2 * .pi)) / 2
        Capsule()
          .fill(Color.theme.stateWorking)
          .frame(width: segmentWidth)
          .offset(x: travel * CGFloat(phase))
      }
    }
  }
}

struct HarnessAdapterCopyGuideRow: View {
  let title: String
  let subtitle: String
  let copied: Bool
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        Text(title)
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
        Text(subtitle)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 0)
      if copied {
        HStack(spacing: Theme.Space.tick) {
          MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
          Text(l10n.string(.harnessAdapterCopied))
        }
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.success)
        .padding(.horizontal, Theme.Space.note)
        .padding(.vertical, Theme.Space.hair)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintSuccess))
        .fixedSize()
      }
    }
  }
}
