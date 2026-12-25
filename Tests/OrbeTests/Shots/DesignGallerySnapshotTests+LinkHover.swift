import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderLinkHoverSnapshots(dir: URL) throws {
    try writePNG(
      LinkHoverFixtures.gallery(),
      size: NSSize(width: 560, height: 560),
      name: "link_hover_states.png",
      dir: dir)
  }
}
