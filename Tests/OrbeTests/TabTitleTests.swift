import XCTest

@testable import Orbe

final class TabTitleTests: OrbeTestCase {

  func testCompactPathHiddenDir() {
    XCTAssertEqual(TabTitle.compactPath(".config/nvim"), ".c/nvim", "隠しdir → .+1字")
  }

  func testCompactPathSingleComponent() {
    XCTAssertEqual(TabTitle.compactPath("Layout"), "Layout", "単一要素＝末尾フル")
    XCTAssertEqual(TabTitle.compactPath("~"), "~", "単一要素 ~")
  }

  func testCompactPathEmptyAndRoot() {
    XCTAssertEqual(TabTitle.compactPath(""), "", "空はそのまま")
    XCTAssertEqual(TabTitle.compactPath("/"), "/", "/ はそのまま")
  }

  private let root = "/Users/me/github/orbe"

  func testDeriveRootExactGivesBasename() {
    XCTAssertEqual(
      TabTitle.derive(pwd: root, root: root), "orbe", "root ちょうど → basename（末尾フルなので不変）")
  }

  func testDeriveUnderRootAnchorsAtRootParent() {
    XCTAssertEqual(
      TabTitle.derive(pwd: root + "/Sources", root: root), "o/Sources",
      "root 直下 → root 名が頭1字圧縮で先頭に付く")
    XCTAssertEqual(
      TabTitle.derive(pwd: root + "/Sources/orbe/Layout", root: root), "o/S/o/Layout",
      "root の深い配下 → root から末尾直前まで頭1字圧縮・末尾フル")
  }

  func testDeriveOutsideRootGivesTildeCompact() {
    let home = NSHomeDirectory()
    XCTAssertEqual(
      TabTitle.derive(pwd: home + "/other/deep", root: home + "/github/orbe"), "~/o/deep",
      "root 外（home 配下）→ ~ 基準 absolute を compact")
  }

  func testDeriveRootNilOrEmptyUsesTilde() {
    let home = NSHomeDirectory()
    XCTAssertEqual(
      TabTitle.derive(pwd: home + "/x/y", root: nil), "~/x/y", "root nil → ~ 基準 compact")
    XCTAssertEqual(
      TabTitle.derive(pwd: home + "/x/y", root: ""), "~/x/y", "root 空 → ~ 基準 compact")
  }

  func testDeriveOutsideHomeKeepsAbsolute() {
    XCTAssertEqual(
      TabTitle.derive(pwd: "/var/log/nginx", root: "/srv/app"), "/v/l/nginx",
      "root 外かつ home 外 → 絶対パスを compact（先頭 / 保持）")
  }

  func testDeriveHandlesTrailingSlash() {
    XCTAssertEqual(
      TabTitle.derive(pwd: root + "/", root: root), "orbe", "末尾 / があっても root ちょうど扱い")
  }
}
