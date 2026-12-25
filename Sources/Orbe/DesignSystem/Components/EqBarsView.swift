import SwiftUI

struct EqBarsView: View {
  let color: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let barWidth: CGFloat = 2
  private let gap: CGFloat = 2
  private let low: CGFloat = 3
  private let high: CGFloat = 10
  private let delays: [Double] = [0, Theme.Motion.eqStagger, Theme.Motion.eqStagger * 2]

  var body: some View {
    if reduceMotion {
      bars(at: Theme.Motion.eq / 4)
    } else {
      TimelineView(.animation) { context in
        bars(at: context.date.timeIntervalSinceReferenceDate)
      }
    }
  }

  private func bars(at t: Double) -> some View {
    HStack(alignment: .bottom, spacing: gap) {
      ForEach(delays, id: \.self) { delay in
        Rectangle().fill(color).frame(width: barWidth, height: height(t, delay))
      }
    }
    .frame(height: high, alignment: .bottom)
  }

  private func height(_ t: Double, _ delay: Double) -> CGFloat {
    var cycle = ((t - delay) / Theme.Motion.eq).truncatingRemainder(dividingBy: 1)
    if cycle < 0 { cycle += 1 }
    let phase = (1 - cos(cycle * 2 * .pi)) / 2
    return low + (high - low) * CGFloat(phase)
  }
}

#Preview("EqBarsView") {
  HStack(spacing: Theme.Space.span) {
    EqBarsView(color: Color.theme.stateDone)
    EqBarsView(color: Color.theme.stateWaiting)
  }
  .padding(Theme.Space.phrase)
  .background(Color.theme.bgSunken)
}
