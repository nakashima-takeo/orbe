import AppKit
import XCTest

@testable import Orbe

/// Home のフォルダの場所と用意を固定する。フォルダは起動時に作り、在れば中身に触らない。
///
/// 壊れると何が起きるか: 人が Home に置いたファイルが起動のたびに失われる。フォルダが無いと、Home で起こすタブの cwd が
/// 解決できない。隔離起動で隔離先を使わないと、検証用のインスタンスが本物の Home を触る。チャネルごとの名前が崩れると、
/// 利用者の Home が空の別のフォルダへ移り、dev と release が同じ Home を共有する。
final class HomeFolderTests: OrbeTestCase {
  /// 起動すると Home のフォルダができ、Home はそこを指す。次の起動は、人が置いたファイルに触らない。
  func testLaunchCreatesTheFolderAndTheNextLaunchLeavesItsContentsAlone() throws {
    XCTAssertFalse(FileManager.default.fileExists(atPath: HomeFolder.url.path), "前提: まだ無い")

    let wc = WindowController()
    XCTAssertEqual(try XCTUnwrap(wc.workspaces.last).rootPath, HomeFolder.url.path)

    let roles = HomeFolder.url.appendingPathComponent("roles.json")
    XCTAssertNoThrow(
      try "人が書いた中身".write(to: roles, atomically: true, encoding: .utf8), "起動でフォルダができている")
    _ = WindowController()
    XCTAssertEqual(try String(contentsOf: roles, encoding: .utf8), "人が書いた中身")
  }

  /// 隔離起動の Home は隔離先の state フォルダの `home/` で、チャネルごとの本物のフォルダではない。
  func testAnIsolatedInstanceKeepsHomeInsideItsStateDir() {
    HomeFolder.urlOverride = nil

    XCTAssertEqual(
      HomeFolder.url.standardizedFileURL.path,
      TestIsolation.stateDir.appendingPathComponent("home").standardizedFileURL.path)
  }

  /// 通常起動の Home はホームディレクトリ直下の、チャネルごとに名前が決まるフォルダ。隔離起動は release でも隔離先を使う。
  /// release の側を通る確認はここだけ（テストは dev で走り、release の出荷前の起動確認は隔離起動）。
  func testHomeIsTheChannelsFolderInTheHomeDirectoryUnlessIsolated() {
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    let isolated = URL(fileURLWithPath: "/tmp/isolated-state", isDirectory: true)

    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: nil, home: home, channel: .release).path,
      "/Users/someone/orbe")
    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: nil, home: home, channel: .dev).path,
      "/Users/someone/orbe-dev")
    XCTAssertEqual(
      HomeFolder.url(isolatedStateDir: isolated, home: home, channel: .release).path,
      "/tmp/isolated-state/home")
  }
}
