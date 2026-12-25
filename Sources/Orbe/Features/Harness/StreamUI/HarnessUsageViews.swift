import SwiftUI

extension HarnessUsageTone {
  func color(normal: Color) -> Color {
    switch self {
    case .normal: normal
    case .warning: Color.theme.stateWaiting
    case .danger: Color.theme.danger
    }
  }
}

struct HarnessUsageBar: View {
  let fraction: Double
  let tone: HarnessUsageTone
  let height: CGFloat
  var normalFill: Color = Color.theme.harnessUsageBarFill

  var body: some View {
    Capsule()
      .fill(Color.theme.harnessUsageBarTrack)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(tone.color(normal: normalFill))
            .frame(width: proxy.size.width * min(max(fraction, 0), 1))
        }
      }
      .frame(height: height)
  }
}

struct HarnessContextRingView: View {
  let fraction: Double
  let tone: HarnessUsageTone

  var body: some View {
    let stroke = Theme.Layout.harnessUsageRingStroke
    ZStack {
      Circle().stroke(Color.theme.harnessUsageBarTrack, lineWidth: stroke)
      Circle()
        .trim(from: 0, to: min(max(fraction, 0), 1))
        .stroke(
          tone.color(normal: Color.theme.textSecondary),
          style: StrokeStyle(lineWidth: stroke, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
    }
    .frame(width: Theme.Layout.harnessUsageRingSize, height: Theme.Layout.harnessUsageRingSize)
  }
}

struct HarnessUsageDivider: View {
  var body: some View {
    Rectangle()
      .fill(Color.theme.surface2)
      .frame(width: Theme.Stroke.hairline, height: Theme.Layout.harnessUsageDividerHeight)
  }
}

struct HarnessQuotaInlineText: View {
  let pool: HarnessQuotaPool
  let now: Date
  let threshold: HarnessFallbackThreshold
  var allowsTruncation = false

  var body: some View {
    content
      .font(Font.theme.harnessPopoverSectionMeta)
      .lineLimit(1)
      .fixedSize(horizontal: !allowsTruncation, vertical: true)
  }

  private var content: some View {
    HStack(spacing: Theme.Layout.harnessUsageInlineGap) {
      if let five = pool.fiveHour {
        part(.fiveHour, five)
          .truncationMode(.tail)
          .layoutPriority(allowsTruncation ? 1 : 0)
      }
      if pool.fiveHour != nil, pool.weekly != nil {
        HarnessUsageDivider()
          .fixedSize()
      }
      if let weekly = pool.weekly {
        part(.weekly, weekly)
          .truncationMode(.tail)
      }
    }
  }

  private func part(_ slot: HarnessQuotaPool.Slot, _ window: HarnessQuotaWindow) -> some View {
    let base =
      "\(HarnessUsagePresentation.windowLabel(slot)) \(HarnessUsagePresentation.usedPercent(window))%"
    let remaining =
      window.reaches(threshold: threshold)
      ? HarnessUsagePresentation.formatResetRemaining(resetsAt: window.resetsAt, now: now) : nil
    return Text(verbatim: remaining.map { "\(base) (\($0))" } ?? base)
      .foregroundStyle(
        HarnessUsagePresentation.quotaTone(window, threshold: threshold)
          .color(normal: Color.theme.textMuted))
  }
}

struct HarnessMiniReserveToggle: View {
  let isReserved: Bool
  let isEnabled: Bool
  let onToggle: () -> Void

  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Layout.harnessReserveLabelGap) {
      if isReserved {
        Text(l10n.string(.harnessUsageReservedLabel))
          .font(Font.theme.harnessPopoverPoolLabel)
          .foregroundStyle(Color.theme.harnessTextSubtle)
      }
      Button(action: onToggle) {
        Capsule()
          .fill(
            isReserved
              ? Color.theme.harnessReserveToggleOffBg : Color.theme.harnessReserveToggleOnBg
          )
          .overlay(
            Capsule().strokeBorder(
              isReserved ? Color.theme.surface1 : Color.clear, lineWidth: Theme.Stroke.hairline)
          )
          .overlay(alignment: isReserved ? .leading : .trailing) {
            Circle()
              .fill(
                isReserved
                  ? Color.theme.harnessReserveToggleOffKnob : Color.theme.harnessReserveToggleOnKnob
              )
              .frame(
                width: Theme.Layout.harnessReserveToggleKnob,
                height: Theme.Layout.harnessReserveToggleKnob
              )
              .padding(.horizontal, Theme.Layout.harnessReserveToggleKnobInset)
          }
          .frame(
            width: Theme.Layout.harnessReserveToggleWidth,
            height: Theme.Layout.harnessReserveToggleHeight
          )
          .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .disabled(!isEnabled)
      .opacity(isEnabled ? 1 : Theme.Opacity.harnessPopoverRowDisabled)
      .help(l10n.string(isReserved ? .harnessUsageReserveOffHelp : .harnessUsageReserveOnHelp))
      .accessibilityLabel(
        l10n.string(isReserved ? .harnessUsageReserveOffHelp : .harnessUsageReserveOnHelp))
    }
  }
}
