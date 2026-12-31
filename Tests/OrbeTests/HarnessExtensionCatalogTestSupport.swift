import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

enum ExtensionCatalogFixture {
  static func write(_ text: String, to url: URL) throws {
    try write(Data(text.utf8), to: url)
  }

  static func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  static func skill(
    in packageRoot: URL, _ name: String, description: String = "説明", body: String = "本文"
  ) throws {
    try write(
      "---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n",
      to: packageRoot.appendingPathComponent("skills/\(name)/SKILL.md"))
  }

  static func agent(
    in packageRoot: URL, _ path: String, description: String = "説明", body: String = ""
  ) throws {
    let quoted = try XCTUnwrap(String(data: JSONEncoder().encode(description), encoding: .utf8))
    try write(
      "---\ndescription: \(quoted)\n---\n\(body)",
      to: packageRoot.appendingPathComponent("agents/\(path).md"))
  }

  static func mcp(in packageRoot: URL, _ json: String) throws {
    try write(json, to: packageRoot.appendingPathComponent("mcp.json"))
  }

  static func hooks(in packageRoot: URL, _ json: String) throws {
    try write(json, to: packageRoot.appendingPathComponent("hooks.json"))
  }

  static func executable(at url: URL, _ body: String = "exit 0") throws {
    try write("#!/bin/sh\n\(body)\n", to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  static func symlink(_ link: URL, to destination: URL) throws {
    try symlink(link, toPath: destination.path)
  }

  static func symlink(_ link: URL, toPath destination: String) throws {
    try FileManager.default.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: destination)
  }

  static func sparseMaxSizeFile(at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(HarnessFileConfinement.Limits.maxMarkdownBytes))
  }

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

  static func canonicalPath(_ url: URL) -> String {
    url.resolvingSymlinksInPath().path
  }

  static func registeredFolder(_ id: String, for userRoot: URL) -> URL {
    registeredFolders(for: userRoot).appendingPathComponent(id, isDirectory: true)
  }

  static func registeredPlugins(for userRoot: URL) -> [HarnessRegisteredPlugin] {
    let root = registeredFolders(for: userRoot)
    let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    return ids.sorted().map { id in
      HarnessRegisteredPlugin(
        id: id, source: .local(path: registeredFolder(id, for: userRoot).path),
        registeredAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }
  }

  private static func registeredFolders(for userRoot: URL) -> URL {
    userRoot.deletingLastPathComponent().appendingPathComponent(
      "\(userRoot.lastPathComponent)-registered", isDirectory: true)
  }

  static func policy(
    trusted: Bool, disabled: Set<String> = [], registeredFor userRoot: URL? = nil
  ) -> HarnessExtensionCatalogPolicy {
    .available(
      isRepositoryTrusted: trusted,
      registeredPlugins: userRoot.map(registeredPlugins)?.compactMap(\.location) ?? [],
      disabledPlugins: disabled)
  }
}

extension OrbeTestCase {
  func loadExtensionCatalog(
    userRoot: URL, repository: URL?, policy: HarnessExtensionCatalogPolicy,
    file: StaticString = #filePath, line: UInt = #line
  ) -> HarnessExtensionCatalog {
    let policy =
      switch policy {
      case .available(let isTrusted, let registered, let disabled) where registered.isEmpty:
        ExtensionCatalogFixture.policy(
          trusted: isTrusted, disabled: disabled, registeredFor: userRoot)
      default: policy
      }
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
  func plugin(_ name: String, _ source: HarnessExtensionSource) -> HarnessExtensionPluginEntry? {
    full.plugins.first { $0.plugin.name == name && $0.plugin.source == source }
  }
}
