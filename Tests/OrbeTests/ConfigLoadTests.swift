import Foundation
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Config.load()` の 3 層読み込み——層1 キュレート既定・層2 user 設定・層3 gui.conf——を
/// 実 libghostty で測る。
///
/// 後勝ち順序が崩れると、GUI の設定パレットで変えた値が user の `~/.config/ghostty` に負けて
/// 画面へ反映されない（あるいは逆に user 設定を無視する）。どちらも診断に出ず値だけが違う。
final class ConfigLoadTests: OrbeTestCase {

  private var dir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    // ghostty_config_new は ghostty_init 前に呼ぶと SIGSEGV する。ランタイムを先に起こす。
    _ = Ghostty.shared
    dir = TestScratch.caseDir
  }

  // MARK: - 観測

  /// 実効 `font-size` を読む。`ghostty_config_get` は書き込むバイト数を型で決めるため、
  /// 型を誤るとメモリを壊す。`font-size` が 4 バイト（f32）であることは実測で確定した。
  private func fontSize(_ cfg: ghostty_config_t) -> Float? {
    var value: Float = 0
    let key = "font-size"
    let ok = key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) }
    return ok ? value : nil
  }

  /// 層1 を「`orbe-defaults.conf` を置いたディレクトリ」（nil で空ディレクトリ）へ向ける。
  private func setDefaultsLayer(_ contents: String?) throws {
    let root = dir.appendingPathComponent("resources-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let contents {
      try contents.write(
        to: root.appendingPathComponent("orbe-defaults.conf"), atomically: true, encoding: .utf8)
    }
    BundledResources.root = root
  }

  /// 層2（user）を実ファイルへ向ける（nil で不在＝読まれない）。
  private func setUserLayer(_ contents: String?) throws {
    let url = dir.appendingPathComponent("user-\(UUID().uuidString.prefix(8)).conf")
    if let contents { try contents.write(to: url, atomically: true, encoding: .utf8) }
    Config.userFileURLOverride = url
  }

  /// 層3（gui.conf）を実ファイルへ向ける（nil で削除＝不在）。
  private func setGuiLayer(_ contents: String?) throws {
    let url = try guiConfFile()
    if let contents {
      try contents.write(to: url, atomically: true, encoding: .utf8)
    } else {
      try? FileManager.default.removeItem(at: url)
    }
  }

  /// ghostty の既定の探索が見る 2 か所（XDG と Application Support）の両方に罠がある状態にし、その 2 か所を返す。XDG の側の罠は
  /// 隔離ハーネスが置いてある。
  ///
  /// Application Support の場所は `NSFileManager` が決めるので、`CFFIXED_USER_HOME` で作業ディレクトリの下へ向ける。Apple の
  /// 公開文書に無い変数なので、効かなければ、利用者の実際の設定を読む前にここで失敗させる。
  private func trapDefaultDiscovery() throws -> [URL] {
    TestEnvironment.set(["CFFIXED_USER_HOME": dir.path])
    let support = try XCTUnwrap(
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first { $0.path.hasPrefix(dir.path + "/") },
      "CFFIXED_USER_HOME で Application Support の場所が変わらない")
    let ghosttySupport = support.appendingPathComponent("com.mitchellh.ghostty", isDirectory: true)
    TestIsolation.plantGhosttyTrap(in: ghosttySupport)
    return [
      TestIsolation.xdgConfigHome.appendingPathComponent("ghostty", isDirectory: true),
      ghosttySupport,
    ]
  }

  /// `Config.load()` が罠を読んだ跡（libghostty の診断）。読んでいなければ空。
  private func loadedTraps() -> [String] {
    let cfg = Config.load()
    defer { ghostty_config_free(cfg) }
    return (0..<ghostty_config_diagnostics_count(cfg))
      .map { String(cString: ghostty_config_get_diagnostic(cfg, $0).message) }
      .filter { $0.contains(TestIsolation.ghosttyTrapKey) }
  }

  private func loadedFontSize() throws -> Float {
    let cfg = Config.load()
    defer { ghostty_config_free(cfg) }
    return try XCTUnwrap(fontSize(cfg), "font-size を読めない")
  }

  // MARK: - 後勝ち順序

  /// 同じキーを 3 層が争うと、層3（gui.conf）＞層2（user）＞層1（同梱既定）の順に勝つ。
  func testLayerPrecedenceIsGuiOverUserOverDefaults() throws {
    try setDefaultsLayer("font-size = 11\n")

    // 17 は libghostty の既定（13）と衝突しない値。既定と同値だと「どの層も読まれなかった」
    // 場合にもこの assert が通ってしまう。
    try setUserLayer("font-size = 12\n")
    try setGuiLayer("font-size = 17\n")
    XCTAssertEqual(try loadedFontSize(), 17, "層3 が全てに勝つ")

    try setGuiLayer(nil)
    XCTAssertEqual(try loadedFontSize(), 12, "層3 が無ければ層2 が層1 に勝つ")

    try setUserLayer(nil)
    XCTAssertEqual(try loadedFontSize(), 11, "層2 も無ければ層1 が残る")
  }

  // MARK: - 既定探索の遮断

  /// `userFileURLOverride` が非 nil なら、層2 はその 1 ファイルに限定され、ghostty 自身の
  /// 既定探索（`~/.config/ghostty` と Application Support）は走らない。
  ///
  /// 隔離ハーネスのうち、Application Support の側の遮断はこの一点だけに依る。ここが崩れると `swift test` が
  /// 開発者の実 ghostty 設定を読み始め、テストは「手元のマシンの状態」を測るものへ変質する。
  /// 既存の後勝ちテストでは検出できない——層2 を不在にしたときに値が入らないことは
  /// 「既定探索が走らなかった」ことを意味せず、罠を置いて初めて区別がつく。
  func testUserOverrideBlocksGhosttyDefaultDiscovery() throws {
    _ = try trapDefaultDiscovery()
    try setDefaultsLayer(nil)
    try setGuiLayer(nil)

    // override が実ファイルを指すとき: 層2 はそのファイルだけ。
    try setUserLayer("font-size = 12\n")
    XCTAssertEqual(try loadedFontSize(), 12, "override が指す 1 ファイルが層2 になる")
    XCTAssertEqual(loadedTraps(), [], "override が実ファイルを指すとき、既定探索の罠を読まない")

    // override が不在ファイルを指すとき（ハーネスが張るのはこの形）: 層2 は空のまま。
    try setUserLayer(nil)
    XCTAssertEqual(
      loadedTraps(), [],
      "override の指す先が不在ファイルでも既定探索へフォールバックせず、罠を読まない（フォールバックすれば実 user 設定が漏れる）")
  }

  /// `testUserOverrideBlocksGhosttyDefaultDiscovery` の対。override が無ければ既定探索が走り、2 か所の罠を読んだ跡が残る。
  /// ghostty が探す場所かファイル名が変わって罠が効かなくなると、ここが落ちる。
  func testDefaultDiscoveryReadsBothTraps() throws {
    let trapped = try trapDefaultDiscovery()
    Config.userFileURLOverride = nil

    let traps = loadedTraps()
    for dir in trapped {
      XCTAssertTrue(
        traps.contains { $0.hasPrefix(dir.path + "/") },
        "\(dir.path) の罠を読んだ跡が無い。testUserOverrideBlocksGhosttyDefaultDiscovery も既定探索を検出できない: \(traps)"
      )
    }
  }
}
