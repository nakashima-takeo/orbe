import SwiftUI

struct HarnessProgressCancelRow: View {
  let text: String
  let fraction: Double?
  let isCancelling: Bool
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        StatusGlyphView(kind: .working, size: 12)
        Text(text)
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

      HarnessProgressBar(fraction: fraction)
    }
    .padding(.vertical, Theme.Space.hair)
  }
}

private struct HarnessProgressBar: View {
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
      VisibleTimelineView(.animation) { date in
        let period = 1.4
        let raw =
          date.timeIntervalSinceReferenceDate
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
