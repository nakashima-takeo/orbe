import SwiftUI
import XCTest

@testable import Orbe

/// 端末リンク ⌘ ホバー URL プレビューの静止 gallery（Dark / Light 両外観）。
/// 見本案 A との 1 項目ずつ突合用に、2 トーン・中央省略・`userinfo@` 分離・`file://`・
/// `\u{XXXX}` 強調（通常 / 省略中盤 / 先頭強 RTL の LTR 固定）・その他 URL／裸パスを 1 枚へ並べる。
extension DesignGallerySnapshotTests {
  func renderLinkHoverSnapshots(dir: URL) throws {
    try writePNG(
      LinkHoverFixtures.gallery(),
      size: NSSize(width: 560, height: 560),
      name: "link_hover_states.png",
      dir: dir)
  }
}
