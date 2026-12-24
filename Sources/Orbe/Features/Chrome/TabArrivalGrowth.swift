import SwiftUI

/// Home から送って増えたセルを、幅 0 から伸ばして現す。
struct TabArrivalGrowth: ViewModifier, Animatable {
  var progress: CGFloat
  /// 打ち切った後も `progress` の補間は続くので、偽なら `progress` によらず全幅にする。
  let isArriving: Bool
  let width: CGFloat

  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let growth = isArriving ? progress : 1
    content
      .frame(width: width * growth, alignment: .leading)
      .clipped()
      .opacity(growth)
  }
}
