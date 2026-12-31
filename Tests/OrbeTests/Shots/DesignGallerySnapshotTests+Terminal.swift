import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderSearchBarSnapshot(dir: URL) throws {
    try writePNG(
      SearchBarFixtures.gallery(), size: NSSize(width: 320, height: 320),
      name: "searchbar.png", dir: dir)
  }

  func renderTerminalStatusSnapshots(dir: URL) throws {
    for language in [Language.ja, .en] {
      try writePNG(
        TerminalStatusFixtures.gallery(language: language),
        size: NSSize(width: 960, height: 1320),
        name: "terminal_status_\(language.rawValue).png", dir: dir)
    }
  }
}
