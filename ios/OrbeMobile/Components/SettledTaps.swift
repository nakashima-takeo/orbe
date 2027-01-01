import SwiftUI

extension View {
  func ignoringTapsOnAppear() -> some View { modifier(SettledTaps()) }
}

private struct SettledTaps: ViewModifier {
  @State private var isSettled = false

  func body(content: Content) -> some View {
    content
      .allowsHitTesting(isSettled)
      .task {
        try? await Task.sleep(for: .milliseconds(350))
        isSettled = true
      }
  }
}
