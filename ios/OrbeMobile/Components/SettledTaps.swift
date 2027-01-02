import SwiftUI

extension View {
  func ignoringTapsOnAppear() -> some View { ignoringTaps(afterChangeOf: 0) }

  func ignoringTaps(afterChangeOf value: some Equatable) -> some View {
    modifier(SettledTaps(value: value))
  }
}

private struct SettledTaps<Value: Equatable>: ViewModifier {
  let value: Value

  @State private var settled: Value?

  func body(content: Content) -> some View {
    content
      .allowsHitTesting(settled == value)
      .task(id: value) {
        guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        settled = value
      }
  }
}
