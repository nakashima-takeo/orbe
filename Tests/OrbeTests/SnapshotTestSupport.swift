import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
class SnapshotTestCase: OrbeTestCase {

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

  func capturePNG(_ view: NSView) -> Data? {
    autoreleasepool {
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
      view.cacheDisplay(in: view.bounds, to: rep)
      return rep.representation(using: .png, properties: [:])
    }
  }

  func settleBeforeCapture() {}

  func previewDir(_ sub: String) -> URL {
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return repoRoot.appendingPathComponent(".preview/\(sub)", isDirectory: true)
  }

  func paletteSnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    PaletteCard(model: model, maxHeight: max(0, canvas.height - Theme.Space.phrase * 2))
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
  }

  func paletteOverlaySnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    ZStack {
      BackgroundGlow()
      PaletteOverlay(model: model)
    }
    .frame(width: canvas.width, height: canvas.height)
  }

  func completionSnapshot(_ model: CompletionListModel) -> some View {
    CompletionList(model: model)
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
  }

  func onboardingSnapshot(_ model: OnboardingModel) -> some View {
    OnboardingCard(model: model)
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
  }

  func languageSelectSnapshot(_ language: Language) -> some View {
    LanguageSelectCard(model: LanguageSelectModel(current: language))
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.theme.bgSunken)
      .environment(\.localization, LocalizationStore(language: language))
  }
}
