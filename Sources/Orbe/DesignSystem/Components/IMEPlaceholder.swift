import AppKit
import SwiftUI

extension View {
  func imePlaceholder(
    _ text: String, showWhenEmpty isEmpty: Bool, focused: Bool, font: Font, color: Color
  ) -> some View {
    modifier(
      IMEPlaceholder(text: text, isEmpty: isEmpty, focused: focused, font: font, color: color))
  }
}

private struct IMEPlaceholder: ViewModifier {
  let text: String
  let isEmpty: Bool
  let focused: Bool
  let font: Font
  let color: Color
  @State private var composing = false

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .leading) {
        if isEmpty && !composing {
          Text(text)
            .font(font)
            .foregroundStyle(color)
            .allowsHitTesting(false)
        }
      }
      .background(MarkedTextObserver(active: focused, composing: $composing))
  }
}

private struct MarkedTextObserver: NSViewRepresentable {
  let active: Bool
  @Binding var composing: Bool

  func makeNSView(context: Context) -> ObserverView {
    ObserverView { composing = $0 }
  }

  func updateNSView(_ nsView: ObserverView, context: Context) {
    nsView.onComposingChange = { composing = $0 }
    nsView.setActive(active)
  }

  final class ObserverView: NSView {
    var onComposingChange: (Bool) -> Void
    private var active = false
    private var observers: [NSObjectProtocol] = []

    init(onComposingChange: @escaping (Bool) -> Void) {
      self.onComposingChange = onComposingChange
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func setActive(_ active: Bool) {
      guard active != self.active else { return }
      self.active = active
      if active {
        subscribe()
      } else {
        unsubscribe()
      }
      scheduleEvaluation()
    }

    private func subscribe() {
      let center = NotificationCenter.default
      for name in [NSTextView.didChangeSelectionNotification, NSText.didChangeNotification] {
        observers.append(
          center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleEvaluation()
          })
      }
    }

    private func unsubscribe() {
      observers.forEach { NotificationCenter.default.removeObserver($0) }
      observers.removeAll()
    }

    private func scheduleEvaluation() {
      DispatchQueue.main.async { [weak self] in self?.evaluate() }
    }

    private func evaluate() {
      onComposingChange(active && IMEComposition.composingTextView(in: window) != nil)
    }
  }
}
