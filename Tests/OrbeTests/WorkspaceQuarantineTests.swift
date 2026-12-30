import AppKit
import XCTest

@testable import Orbe

final class WorkspaceQuarantineTests: OrbeTestCase {

  private let corruptJSON = """
    {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
    {"name":"alpha","rootPath":"/tmp/alpha","activeTab":0,"tabs":[{"cwd":"/tmp/alpha"}]},\
    {"name":"bravo","rootPath":"/tmp/bravo","activeTab":0,"tabs":[{"cwd":
    """

  private func quarantineFiles() throws -> [URL] {
    let dir = try workspacesFile().deletingLastPathComponent()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return names.filter { $0.hasPrefix("workspaces-broken-") && $0.hasSuffix(".json") }
      .sorted().map { dir.appendingPathComponent($0) }
  }

  private func healthyFile() -> WorkspacesFile {
    WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "kept", rootPath: "/tmp/kept", activeTab: 0,
          tabs: [TabState(cwd: "/tmp/kept", agent: nil, explicitTitle: nil)])
      ])
  }

  func testCorruptFileIsQuarantinedWithOriginalBytes() throws {
    let url = try workspacesFile()
    try Data(corruptJSON.utf8).write(to: url)

    XCTAssertNil(WorkspacePersistence.load(), "壊れた JSON は load で nil（呼び出し側が既定 fallback）")

    let quarantined = try quarantineFiles()
    XCTAssertEqual(quarantined.count, 1, "壊れた原本は退避物としてちょうど 1 件残る")
    XCTAssertEqual(
      try Data(contentsOf: XCTUnwrap(quarantined.first)), Data(corruptJSON.utf8),
      "退避物は原本とバイト単位で一致する（読めないファイルもそのまま残す）")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: url.path),
      "原位置は空く（直後の save が新しい既定ファイルを作る＝二重に同じ内容を持たない）")
  }

  func testMissingFileIsNotQuarantined() throws {
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: try workspacesFile().path), "前提: 原本は不在")

    XCTAssertNil(WorkspacePersistence.load(), "不在なら load は nil（初回起動の正常系）")

    XCTAssertEqual(try quarantineFiles().count, 0, "失う構成が無いので退避物を 1 件も作らない")
    let healthy = healthyFile()
    WorkspacePersistence.save(healthy)
    XCTAssertEqual(
      WorkspacePersistence.load(), healthy, "初回起動の保存は通常どおりディスクへ届く")
  }

  func testQuarantineKeepsOnlyTheNewest() throws {
    let url = try workspacesFile()
    let dir = url.deletingLastPathComponent()
    let stale = dir.appendingPathComponent("workspaces-broken-19700101-000000.json")
    try Data("stale".utf8).write(to: stale)
    try Data(corruptJSON.utf8).write(to: url)

    XCTAssertNil(WorkspacePersistence.load())

    let quarantined = try quarantineFiles()
    XCTAssertEqual(quarantined.count, 1, "退避物は常に最新 1 件だけ")
    XCTAssertEqual(
      try Data(contentsOf: XCTUnwrap(quarantined.first)), Data(corruptJSON.utf8),
      "残るのは今回の原本（消えるのは常により古く価値の低い控え）")
  }

  func testSaveIsBlockedWhenQuarantineFails() throws {
    let url = try workspacesFile()
    let dir = url.deletingLastPathComponent()
    try Data(corruptJSON.utf8).write(to: url)

    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    let probe = dir.appendingPathComponent("probe")
    if (try? Data().write(to: probe)) != nil {
      try? fm.removeItem(at: probe)
      throw XCTSkip("ディレクトリ権限が効かない環境（root 等）では退避失敗を作れない")
    }

    XCTAssertNil(WorkspacePersistence.load(), "退避に失敗しても load は nil を返す（起動は続く）")

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    WorkspacePersistence.save(healthyFile())

    XCTAssertEqual(
      try Data(contentsOf: url), Data(corruptJSON.utf8),
      "退避できなかった原本は既定構成で潰さない（保全に失敗したら書かない）")
  }

  func testGuardClearsWhenTheNextLoadQuarantinesSuccessfully() throws {
    let url = try workspacesFile()
    let dir = url.deletingLastPathComponent()
    try Data(corruptJSON.utf8).write(to: url)

    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    let probe = dir.appendingPathComponent("probe")
    if (try? Data().write(to: probe)) != nil {
      try? fm.removeItem(at: probe)
      throw XCTSkip(
        "ディレクトリ権限が効かない環境（root 等）では退避失敗を作れない"
          + "（退避成功後の保存は testLaunchWithCorruptFileKeepsOriginalInQuarantine が無条件に見る）")
    }
    XCTAssertNil(WorkspacePersistence.load(), "1 回目: 退避に失敗しても load は nil")

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    XCTAssertEqual(
      try Data(contentsOf: url), Data(corruptJSON.utf8), "前提: 退避に失敗した原本は原位置に残る")
    XCTAssertNil(WorkspacePersistence.load(), "2 回目: 退避が成功しても load は nil")
    XCTAssertEqual(try quarantineFiles().count, 1, "2 回目で原本が退避されている")

    let healthy = healthyFile()
    WorkspacePersistence.save(healthy)

    XCTAssertEqual(
      WorkspacePersistence.load(), healthy,
      "退避に成功した load がガードを解く（一度失敗したプロセスが永久に保存しなくならない）")
  }

  func testLaunchWithCorruptFileKeepsOriginalInQuarantine() throws {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Data(corruptJSON.utf8).write(to: workspacesFile())

    let wc = WindowController()
    wc.session.flushSave()

    XCTAssertEqual(wc.window.title, "default", "壊れた JSON では既定 workspace で起動する")
    let quarantined = try quarantineFiles()
    XCTAssertEqual(quarantined.count, 1, "起動直後の保存に潰される前に原本が退避されている")
    XCTAssertEqual(
      try Data(contentsOf: XCTUnwrap(quarantined.first)), Data(corruptJSON.utf8),
      "退避物は原本とバイト単位で一致する（手で rename すれば復旧できる）")
    XCTAssertEqual(
      WorkspacePersistence.load()?.workspaces.map(\.name), ["default", "Home"],
      "workspaces.json は既定構成で書き直されている（次回起動からは正常）")
  }
}
