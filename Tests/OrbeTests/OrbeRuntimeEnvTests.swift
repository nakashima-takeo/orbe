import OrbeTestSupport
import XCTest

@testable import Orbe

/// 別の Orbe のタブから引き継いだ値について。起動時に外すタブの印は、タブへ注入する集合と同じ定義から導かれる。PATH から外すのは
/// Orbe の GUI 本体のディレクトリだけ。
///
/// 壊れると何が起きるか。別の Orbe のタブから起動した Orbe の子（git の hook・エディタ・裏の agent）が親のタブを名乗り、
/// 親の Orbe のタブの状態として報告する。注入しない `ORBE_STATE_DIR` まで外すと、隔離インスタンスの子が本物の state を参照する。
/// PATH に GUI 本体のディレクトリが残ると、タブで `orbe` と入力したときに GUI が起動する。外しすぎると、利用者のコマンドがタブで
/// 見つからなくなる。
final class OrbeRuntimeEnvTests: OrbeTestCase {
  /// タブへ注入する印は全て外す一覧に入っていて、注入しない変数は入っていない。
  func testStrippedMarkersAreExactlyWhatTabsReceive() {
    var env: [String: String] = [:]
    OrbeRuntimeEnv.inject(into: &env, tabId: 1)

    let injected = Set(env.keys.filter { $0 != "PATH" })

    XCTAssertTrue(injected.isSubset(of: OrbeRuntimeEnv.markerNames), "\(injected)")
    XCTAssertTrue(injected.contains("ORBE_TAB"))
    XCTAssertFalse(OrbeRuntimeEnv.markerNames.contains("ORBE_STATE_DIR"))
    XCTAssertFalse(OrbeRuntimeEnv.markerNames.contains("PATH"))
  }

  /// 利用者の `orbe` コマンドがあるディレクトリと、ほかのアプリのディレクトリは、順序を保って残る。
  func testOnlyOrbeGUIDirectoriesAreRemovedFromTheInheritedPath() throws {
    let userBin = try makeDirectory("bin", executable: "orbe")
    let orbeDev = try makeDirectory("Orbe Dev.app/Contents/MacOS", executable: "Orbe")
    let otherApp = try makeDirectory("Other.app/Contents/MacOS", executable: "Other")
    let inherited = [userBin, orbeDev, otherApp, "/usr/bin"].joined(separator: ":")

    XCTAssertEqual(
      OrbeRuntimeEnv.removingGUIDirectories(from: inherited),
      [userBin, otherApp, "/usr/bin"].joined(separator: ":"))
  }

  private func makeDirectory(_ path: String, executable: String) throws -> String {
    let directory = TestScratch.caseDir.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent(executable).path
    FileManager.default.createFile(
      atPath: file, contents: Data(), attributes: [.posixPermissions: 0o755])
    return directory.path
  }
}
