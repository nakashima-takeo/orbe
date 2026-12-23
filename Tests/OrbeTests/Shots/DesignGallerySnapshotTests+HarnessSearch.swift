import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 会話内検索の静止画（一致あり・一致なし・背景透過）。
extension DesignGallerySnapshotTests {
  func renderHarnessSearchSnapshots(size: NSSize, dir: URL) throws {
    try writeInteractiveHarnessPair(
      harnessSearchShot("harness_search_match.png", size: size, needle: "検索"), dir: dir)
    try writeInteractiveHarnessPair(
      harnessSearchShot("harness_search_no_match.png", size: size, needle: "該当しない語"), dir: dir)
    for blur in [true, false] {
      try writePNG(
        HarnessSearchTranslucentStage(blur: blur), size: NSSize(width: 520, height: 160),
        name: blur ? "harness_search_translucent.png" : "harness_search_translucent_no_blur.png",
        dir: dir)
    }
  }

  private func harnessSearchShot(
    _ name: String, size: NSSize, needle: String
  ) -> InteractiveHarnessShot {
    InteractiveHarnessShot(
      name: name, size: size, focus: .search,
      makeModel: {
        let model = DesignSceneFixtures.harnessSearchOverviewModel()
        model.presentSearch()
        return model
      },
      prepare: { $0.updateSearchNeedle(needle) },
      waitUntil: { $0.search.bar.matchTotal != nil })
  }
}

/// 透けた面の上の検索バー。後ろの模様で透け方を見せる。
private struct HarnessSearchTranslucentStage: View {
  let blur: Bool
  private let model: HarnessStreamModel

  init(blur: Bool) {
    self.blur = blur
    model = DesignSceneFixtures.harnessSearchOverviewModel()
    model.presentSearch()
  }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      HStack(spacing: 0) {
        ForEach(0..<26, id: \.self) { index in
          index.isMultiple(of: 2) ? Color.theme.accentPrimary : Color.theme.bgBase
        }
      }
      HarnessStreamSearchBarView(stream: model)
    }
    .environment(
      \.chromeTranslucency,
      ChromeTranslucency(effectiveOpacity: 0.6, translucent: true, blur: blur)
    )
    .environment(\.localization, LocalizationStore(language: .ja))
  }
}
