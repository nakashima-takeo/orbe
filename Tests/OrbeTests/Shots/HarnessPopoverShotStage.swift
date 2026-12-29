import SwiftUI

@testable import Orbe

@MainActor
@Observable
final class HarnessPopoverShotAnchor {
  var kind: HarnessPopoverAnchorKind {
    didSet { track() }
  }
  private var revision = 0
  @ObservationIgnored private(set) var isShown = false
  @ObservationIgnored private let stream: HarnessStreamModel

  init(stream: HarnessStreamModel, kind: HarnessPopoverAnchorKind) {
    self.stream = stream
    self.kind = kind
    track()
  }

  var geometry: HarnessPopoverAnchorGeometry? {
    _ = revision
    return stream.popoverAnchorHost.geometry(for: kind)
  }

  func markShown() { isShown = true }

  private func track() {
    stream.activePopoverKind = kind
    stream.popoverAnchorHost.startTracking(kind) { [weak self] in self?.revision += 1 }
  }
}

struct HarnessPopoverShotStage<Ground: View, Card: View>: View {
  let anchor: HarnessPopoverShotAnchor
  var preferredWidth: CGFloat?
  @ViewBuilder let ground: () -> Ground
  @ViewBuilder let card: (CGFloat) -> Card

  var body: some View {
    ZStack {
      ground()
      if let geometry = anchor.geometry {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, preferredWidth: preferredWidth, anchor: geometry,
          topSafeInset: Theme.Space.step, onDismiss: {}, content: card
        )
        .onAppear { anchor.markShown() }
      }
    }
    .environment(\.chromeTranslucency, ChromeTranslucency())
    .environment(\.localization, LocalizationStore(language: .ja))
    .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}

extension HarnessPopoverShotStage where Ground == HarnessTabScreenView {
  init(
    stream: HarnessStreamModel,
    anchor: HarnessPopoverShotAnchor,
    preferredWidth: CGFloat? = nil,
    @ViewBuilder card: @escaping (CGFloat) -> Card
  ) {
    self.init(
      anchor: anchor, preferredWidth: preferredWidth,
      ground: { HarnessTabScreenView(model: stream) }, card: card)
  }
}
