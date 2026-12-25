import Foundation
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ConfigLoadTests: OrbeTestCase {

  private var dir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
    dir = TestScratch.caseDir
  }

  private func fontSize(_ cfg: ghostty_config_t) -> Float? {
    var value: Float = 0
    let key = "font-size"
    let ok = key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) }
    return ok ? value : nil
  }

  private func setDefaultsLayer(_ contents: String?) throws {
    let root = dir.appendingPathComponent("resources-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let contents {
      try contents.write(
        to: root.appendingPathComponent("orbe-defaults.conf"), atomically: true, encoding: .utf8)
    }
    BundledResources.root = root
  }

  private func setUserLayer(_ contents: String?) throws {
    let url = dir.appendingPathComponent("user-\(UUID().uuidString.prefix(8)).conf")
    if let contents { try contents.write(to: url, atomically: true, encoding: .utf8) }
    Config.userFileURLOverride = url
  }

  private func setGuiLayer(_ contents: String?) throws {
    let url = try guiConfFile()
    if let contents {
      try contents.write(to: url, atomically: true, encoding: .utf8)
    } else {
      try? FileManager.default.removeItem(at: url)
    }
  }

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

  func testLayerPrecedenceIsGuiOverUserOverDefaults() throws {
    try setDefaultsLayer("font-size = 11\n")

    try setUserLayer("font-size = 12\n")
    try setGuiLayer("font-size = 17\n")
    XCTAssertEqual(try loadedFontSize(), 17, "層3 が全てに勝つ")

    try setGuiLayer(nil)
    XCTAssertEqual(try loadedFontSize(), 12, "層3 が無ければ層2 が層1 に勝つ")

    try setUserLayer(nil)
    XCTAssertEqual(try loadedFontSize(), 11, "層2 も無ければ層1 が残る")
  }

  func testUserOverrideBlocksGhosttyDefaultDiscovery() throws {
    _ = try trapDefaultDiscovery()
    try setDefaultsLayer(nil)
    try setGuiLayer(nil)

    try setUserLayer("font-size = 12\n")
    XCTAssertEqual(try loadedFontSize(), 12, "override が指す 1 ファイルが層2 になる")
    XCTAssertEqual(loadedTraps(), [], "override が実ファイルを指すとき、既定探索の罠を読まない")

    try setUserLayer(nil)
    XCTAssertEqual(
      loadedTraps(), [],
      "override の指す先が不在ファイルでも既定探索へフォールバックせず、罠を読まない（フォールバックすれば実 user 設定が漏れる）")
  }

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
