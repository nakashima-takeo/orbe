import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 描画と出力先の基盤。オフスクリーン描画（`NSHostingView`＋`cacheDisplay`）・出力先解決・カードを地に置く view ビルダを持つ。
/// 撮影道具（gallery と flow）は `ShotTestCase` を経て使う。描いた画を確かめる通常のテスト（`PaletteCardQueryTests`・
/// `WorktreeCleanRowRenderTests`・`WorktreePaletteRefreshRowRenderTests`）は、これを直に継承する。
@MainActor
class SnapshotTestCase: OrbeTestCase {

  // MARK: - 描画

  /// `ready` があれば、窓に載せた後それが成り立つまで待ってから撮る——本物の面を載せ直すと、面が見えなくなって見え直した
  /// ことになり、観測が読み直す（gallery の撮る姿は読み終わった姿）。
  func renderPNG<V: View>(
    _ view: V, size: NSSize, dark: Bool, until ready: (() -> Bool)? = nil
  ) -> Data? {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = appearance

    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    if let ready { pumpMain(until: ready, "載せ直した面の読み直しが終わる") }
    settleBeforeCapture()

    return capturePNG(host)
  }

  /// `view` をその場で描いて PNG にする。描いた画像は戻る前に手放す——gallery は 1 つのテストで数百枚を撮るので、テストの
  /// 終わりまで残すとメモリを使い切る。
  func capturePNG(_ view: NSView) -> Data? {
    autoreleasepool {
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
      view.cacheDisplay(in: view.bounds, to: rep)
      return rep.representation(using: .png, properties: [:])
    }
  }

  /// 撮る直前に呼ぶ。既定は何もしない（`cacheDisplay` は、その場で描く）。
  func settleBeforeCapture() {}

  /// repo 内 `.preview/<sub>` を返す。このファイル: <repo>/Tests/OrbeTests/...swift → 3 階層上が repo root。
  func previewDir(_ sub: String) -> URL {
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return repoRoot.appendingPathComponent(".preview/\(sub)", isDirectory: true)
  }

  // MARK: - カードを地に置く view ビルダ（gallery / flow 共通）

  /// パレットカードを scrim 地に置いたスナップショット用ビュー。カードの高さ上限は**このヘルパが
  /// 敷くキャンバスそのもの**（`canvas` − 上下 padding）で、呼び出し側が `writePNG(size:)` へ
  /// 渡す寸法と一致させる。既定値は持たせない——どの画も自分のキャンバスに対して正直になる。
  func paletteSnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    PaletteCard(model: model, maxHeight: max(0, canvas.height - Theme.Space.phrase * 2))
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
  }

  /// パレットを overlay ごと（地の glow ＋ scrim ＋ 上端アンカー）撮るビュー。
  /// **上端アンカーが低窓で譲る様子は overlay を通さないと出ない**ので、収まりの検証はこちらを使う。
  func paletteOverlaySnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    ZStack {
      BackgroundGlow()
      PaletteOverlay(model: model)
    }
    .frame(width: canvas.width, height: canvas.height)
  }

  /// 補完 popup を端末地（bg.base＝ターミナル Mocha base）に重ねたスナップショット用ビュー。
  /// scrim を持たない実機と同条件で、e2 影が端末から popup を持ち上げるかを見る。
  func completionSnapshot(_ model: CompletionListModel) -> some View {
    CompletionList(model: model)
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
  }

  /// Onboarding カードを scrim 地に置いたスナップショット用ビュー。
  func onboardingSnapshot(_ model: OnboardingModel) -> some View {
    OnboardingCard(model: model)
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
  }

  /// 初回言語選択カードを scrim 地に置いたスナップショット用ビュー。言語は明示注入して描画を決定化する
  /// （chrome は `@Environment(\.localization)` で現在言語を読むため）。
  func languageSelectSnapshot(_ language: Language) -> some View {
    LanguageSelectCard(model: LanguageSelectModel(current: language))
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
      .environment(\.localization, LocalizationStore(language: language))
  }
}
