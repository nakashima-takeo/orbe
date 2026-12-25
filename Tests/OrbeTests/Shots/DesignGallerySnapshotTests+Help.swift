import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHelpSnapshots(dir: URL) throws {
    func write(
      _ name: String, _ model: HelpModel, stage: NSSize = NSSize(width: 920, height: 720)
    ) throws {
      try writePNG(
        ZStack {
          BackgroundGlow()
          HelpOverlay(model: model)
        }
        .frame(width: stage.width, height: stage.height)
        .environment(\.localization, LocalizationStore(language: .ja)),
        size: stage, name: name, dir: dir)
    }

    try write("help_top.png", HelpModel())

    let all = HelpModel()
    all.category = .all
    try write("help_list.png", all)

    let search = HelpModel()
    search.query = "タブ"
    try write("help_search.png", search)

    let lit = HelpModel()
    lit.fkey = "t"
    lit.pressed = ["cmd", "shift"]
    try write("help_keyboard_lit.png", lit)

    let match = HelpModel()
    match.pressed = ["cmd", "r"]
    match.syncPressedMatch(LocalizationStore(language: .ja))
    try write("help_pressed_match.png", match)

    let small = HelpModel()
    small.category = .all
    try write("help_small.png", small, stage: NSSize(width: 640, height: 520))
    try write("help_tiny.png", HelpModel(), stage: NSSize(width: 420, height: 360))
  }
}
