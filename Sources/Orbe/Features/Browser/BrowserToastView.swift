import AppKit
import Observation
import SwiftUI

/// ブラウザ層右下に短時間表示する非対話トーストの観測モデル。
@Observable @MainActor
final class BrowserToastModel {
  private(set) var message: String?

  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var cancelHide: (() -> Void)?

  func show(_ text: String, duration: TimeInterval = 2.4) {
    cancelHide?()
    cancelHide = nil
    generation &+= 1
    let currentGen = generation
    message = text
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == currentGen else { return }
        self.message = nil
        self.cancelHide = nil
      }
    }
    cancelHide = { item.cancel() }
    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
  }

  func clear() {
    cancelHide?()
    cancelHide = nil
    generation &+= 1
    message = nil
  }
}

/// 右下非対話トースト表示。
struct BrowserToastView: View {
  let model: BrowserToastModel

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Color.clear
      if let message = model.message {
        GlassPanel(level: .popup, cornerRadius: Theme.Layout.browserToastRadius) {
          HStack(spacing: Theme.Space.step) {
            Circle()
              .fill(Color.theme.accentBright)
              .frame(width: 6, height: 6)
            Text(message)
              .font(Font.theme.browserSidebarAction)
              .foregroundStyle(Color.theme.textPrimary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 9)
        }
        .padding(.trailing, Theme.Layout.browserToastMargin)
        .padding(.bottom, Theme.Layout.browserToastMargin)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
  }
}

/// 完全非対話のトースト host。常に `hitTest == nil` で背後操作を一切妨げない。
final class BrowserToastHost: NSHostingView<BrowserToastView> {
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
