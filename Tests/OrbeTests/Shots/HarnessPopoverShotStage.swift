import SwiftUI

@testable import Orbe

/// 撮影用のポップオーバー位置。本番の `WindowController.refreshHarnessPopoverAnchor()` と同じく、
/// 画面側が記録したカード外枠とトリガーの矩形を追跡して受け取る（舞台はウィンドウ原点に置くので座標はそのまま使える）。
@MainActor
@Observable
final class HarnessPopoverShotAnchor {
  /// 表示中のポップオーバー。切り替えるとツールバーの開状態と追跡対象も切り替わる。
  var kind: HarnessPopoverAnchorKind {
    didSet { track() }
  }
  private var revision = 0
  /// 器が画面に載ったか。最初の描画ではカード矩形の記録が次のランループへずれるため、矩形の有無でなくこれで撮る時機を決める。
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

/// ハーネス画面（または任意の地）の上に、カード直結ポップオーバーを本番と同じ層で重ねる撮影用の舞台。
struct HarnessPopoverShotStage<Ground: View, Card: View>: View {
  let anchor: HarnessPopoverShotAnchor
  @ViewBuilder let ground: () -> Ground
  @ViewBuilder let card: (CGFloat) -> Card

  var body: some View {
    ZStack {
      ground()
      if let geometry = anchor.geometry {
        HarnessAnchoredPopoverOverlay(
          kind: anchor.kind, anchor: geometry, topSafeInset: Theme.Space.step, onDismiss: {},
          content: card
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
    @ViewBuilder card: @escaping (CGFloat) -> Card
  ) {
    self.init(anchor: anchor, ground: { HarnessTabScreenView(model: stream) }, card: card)
  }
}

/// Usage フッター帯だけをカード幅で置いた地（0 ターン目ドラフトなど、画面全体をまだ組めない状態の帯を見る）。
struct HarnessUsageFooterShotGround: View {
  let target: HarnessUsageTarget
  @Environment(\.chromeTranslucency) private var translucency

  var body: some View {
    HarnessUsageFooterStrip(target: target, isOpen: false, onTap: {})
      .padding(.horizontal, Theme.Layout.harnessUsageFooterInset)
      .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(translucency.baseFill)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}

/// 0 ターン目ドラフトの中央カードを模した地（カードを縦中央に置き、ポップオーバーを直下へ出す）。
struct HarnessCenteredCardShotGround: View {
  let stream: HarnessStreamModel
  @Environment(\.chromeTranslucency) private var translucency

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      HarnessComposerCardView(
        composer: stream.composer, inquiryDock: stream.inquiryDock, stream: stream)
      Spacer(minLength: 0)
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(translucency.baseFill)
    .coordinateSpace(.harnessScreen)
  }
}
