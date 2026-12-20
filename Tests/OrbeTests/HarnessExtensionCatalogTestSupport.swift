import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 拡張カタログ（`plugins/`・`skills/`・`roles.json`・`mcp.json`・`hooks.json`）のファイル配置を組み立てる。
enum ExtensionCatalogFixture {
  static func write(_ text: String, to url: URL) throws {
    try write(Data(text.utf8), to: url)
  }

  static func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  /// `<packageRoot>/skills/<name>/SKILL.md` を書く。
  static func skill(
    in packageRoot: URL, _ name: String, description: String = "説明", body: String = "本文"
  ) throws {
    try write(
      "---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n",
      to: packageRoot.appendingPathComponent("skills/\(name)/SKILL.md"))
  }

  static func roles(in packageRoot: URL, _ json: String) throws {
    try write(json, to: packageRoot.appendingPathComponent("roles.json"))
  }

  static func mcp(in packageRoot: URL, _ json: String) throws {
    try write(json, to: packageRoot.appendingPathComponent("mcp.json"))
  }

  static func hooks(in packageRoot: URL, _ json: String) throws {
    try write(json, to: packageRoot.appendingPathComponent("hooks.json"))
  }

  /// 実行権限付きのシェルスクリプトを書く。
  static func executable(at url: URL, _ body: String = "exit 0") throws {
    try write("#!/bin/sh\n\(body)\n", to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  static func symlink(_ link: URL, to destination: URL) throws {
    try FileManager.default.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: destination.path)
  }

  /// 中身を書かずに 1 MiB（単一ファイル上限ちょうど）のファイルを作る。層予算を消費させるために使う。
  static func sparseMaxSizeFile(at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(HarnessFileConfinement.Limits.maxMarkdownBytes))
  }

  /// 層予算（64 MiB）を単独で使い切る数の 1 MiB の `SKILL.md` を `<packageRoot>/skills/` に置く。
  static func budgetExhaustingSkills(in packageRoot: URL) throws {
    let count =
      HarnessExtensionPackageReader.LayerBudget.maxBytes
      / HarnessFileConfinement.Limits.maxMarkdownBytes
      + 1
    for index in 0..<count {
      try sparseMaxSizeFile(
        at: packageRoot.appendingPathComponent(String(format: "skills/hog%03d/SKILL.md", index)))
    }
  }

  /// シンボリックリンクを解決し `/private` を外した実体パス（両層が保持するパスの形）。
  static func canonicalPath(_ url: URL) -> String {
    url.resolvingSymlinksInPath().path
  }

  static func policy(
    trusted: Bool, disabled: Set<String> = []
  ) -> HarnessExtensionCatalogPolicy {
    .available(isRepositoryTrusted: trusted, disabledPlugins: disabled)
  }
}

extension OrbeTestCase {
  /// 両経路で読み込み、実行用ビューが一致すること（2 経路の等価性）を毎回確かめたうえで設定確認用の結果を返す。
  func loadExtensionCatalog(
    userRoot: URL, repository: URL?, policy: HarnessExtensionCatalogPolicy,
    file: StaticString = #filePath, line: UInt = #line
  ) -> HarnessExtensionCatalog {
    let runtime = HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repository?.path, policyForTarget: { _ in policy })
    let catalog = HarnessExtensionCatalogLoader.loadForInspection(
      userRoot: userRoot, repositoryPath: repository?.path, policyForTarget: { _ in policy })
    XCTAssertEqual(
      runtime.runtime, catalog.runtime, "loadRuntime と loadForInspection の実行用ビューが一致する",
      file: file, line: line)
    return catalog
  }
}

extension HarnessExtensionResolution {
  var value: Value? {
    if case .available(let value) = self { return value }
    return nil
  }

  var reason: String? {
    if case .unavailable(let reason) = self { return reason }
    return nil
  }
}

extension HarnessExtensionCatalog {
  func plugin(_ name: String, _ source: HarnessRoleSource) -> HarnessExtensionPluginEntry? {
    full.plugins.first { $0.plugin.name == name && $0.plugin.source == source }
  }
}
