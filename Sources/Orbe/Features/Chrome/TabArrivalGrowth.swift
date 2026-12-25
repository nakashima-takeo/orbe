import SwiftUI

struct TabArrivalGrowth: ViewModifier, Animatable {
  var progress: CGFloat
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
