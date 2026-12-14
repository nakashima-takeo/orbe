import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterPersistenceVerifyTests` 用の破損・改竄ケース定義。
extension HarnessAdapterPersistenceVerifyTests {
  func pointerCorruptionCases() -> [Mutator] {
    func writePtr(_ body: String) -> (URL) throws -> Void {
      { try Data(body.utf8).write(to: $0.appendingPathComponent("current.json")) }
    }
    let id = UUID().uuidString
    return [
      (
        "symlink",
        { kindDir in
          let cur = kindDir.appendingPathComponent("current.json")
          let extDir = TestScratch.caseDir.appendingPathComponent(
            "ext-ptr-\(UUID().uuidString)", isDirectory: true)
          try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
          let ext = extDir.appendingPathComponent("current.json")
          try FileManager.default.moveItem(at: cur, to: ext)
          try FileManager.default.createSymbolicLink(at: cur, withDestinationURL: ext)
        }
      ),
      (
        "directory",
        { kindDir in
          let cur = kindDir.appendingPathComponent("current.json")
          try FileManager.default.removeItem(at: cur)
          try FileManager.default.createDirectory(at: cur, withIntermediateDirectories: true)
        }
      ),
      ("empty", writePtr("")),
      (
        "oversize",
        { try self.padFile($0.appendingPathComponent("current.json"), to: 64 * 1024 + 1) }
      ),
      ("bad-json", writePtr("{")),
      (
        "bad-schema",
        {
          try self.replaceInFile(
            $0.appendingPathComponent("current.json"),
            of: #""schemaVersion" : 1"#, with: #""schemaVersion" : 2"#)
        }
      ),
      (
        "wrong-kind",
        {
          try self.replaceInFile(
            $0.appendingPathComponent("current.json"),
            of: #""kind" : "claude""#, with: #""kind" : "codex""#)
        }
      ),
      ("lowercase-uuid", { try self.renameGenerationToLowercase(in: $0) }),
      (
        "missing-generation",
        writePtr(#"{"schemaVersion":1,"kind":"claude","generation":"\#(id)"}"#)
      ),
    ]
  }

  func manifestHeaderCorruptionCases() -> [Mutator] {
    func swapManifest(_ old: String, _ new: String) -> (URL) throws -> Void {
      { try self.replaceInManifest(in: $0, of: old, with: new) }
    }
    return [
      (
        "gen-symlink",
        { genDir in
          let real = genDir.deletingLastPathComponent().appendingPathComponent("real-gen")
          try FileManager.default.moveItem(at: genDir, to: real)
          try FileManager.default.createSymbolicLink(at: genDir, withDestinationURL: real)
        }
      ),
      (
        "payload-symlink",
        { genDir in
          let payload = genDir.appendingPathComponent("payload")
          let real = genDir.appendingPathComponent("real-payload")
          try FileManager.default.moveItem(at: payload, to: real)
          try FileManager.default.createSymbolicLink(at: payload, withDestinationURL: real)
        }
      ),
      (
        "manifest-missing",
        { try FileManager.default.removeItem(at: $0.appendingPathComponent("manifest.json")) }
      ),
      ("manifest-empty", { try Data().write(to: $0.appendingPathComponent("manifest.json")) }),
      (
        "manifest-oversize",
        { try self.padFile($0.appendingPathComponent("manifest.json"), to: 1024 * 1024 + 1) }
      ),
      ("unknown-dist-type", swapManifest(#""type" : "binary""#, #""type" : "uvx""#)),
      ("bad-schema", swapManifest(#""schemaVersion" : 1"#, #""schemaVersion" : 9"#)),
      ("wrong-kind", swapManifest(#""kind" : "claude""#, #""kind" : "codex""#)),
      (
        "wrong-registry-id",
        swapManifest(#""registryId" : "claude-acp""#, #""registryId" : "codex-acp""#)
      ),
      (
        "negative-timestamp",
        swapManifest(#""installedAtMillis" : 1700000000000"#, #""installedAtMillis" : -1"#)
      ),
    ]
  }

  func binaryFieldCorruptionCases() -> [Mutator] {
    [
      (
        "wrong-platform",
        {
          try self.replaceInManifest(
            in: $0, of: #""platform" : "darwin-aarch64""#, with: #""platform" : "linux-x86_64""#)
        }
      ),
      (
        "http-archive-url",
        {
          try self.replaceInManifest(
            in: $0, of: "https://example.com/", with: "http://example.com/")
        }
      ),
      (
        "uppercase-sha256",
        {
          try self.replaceInManifest(
            in: $0, of: String(repeating: "a", count: 64), with: String(repeating: "A", count: 64))
        }
      ),
      (
        "non-normalized-cmd",
        {
          try self.replaceInManifest(
            in: $0, of: #""cmd" : "bin/adapter""#, with: #""cmd" : "./bin/adapter""#)
        }
      ),
      (
        "forbidden-env",
        {
          try self.replaceInManifest(
            in: $0, of: #""env" : {"#, with: #""env" : { "ZDOTDIR" : "/tmp""#)
        }
      ),
      (
        "cmd-missing",
        { try FileManager.default.removeItem(at: $0.appendingPathComponent("payload/bin/adapter")) }
      ),
      (
        "cmd-escape-symlink",
        { genDir in
          let cmd = genDir.appendingPathComponent("payload/bin/adapter")
          let ext = TestScratch.caseDir.appendingPathComponent("ext-bin-\(UUID().uuidString)")
          try Data("#!/bin/sh\n".utf8).write(to: ext)
          try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ext.path)
          try FileManager.default.removeItem(at: cmd)
          try FileManager.default.createSymbolicLink(at: cmd, withDestinationURL: ext)
        }
      ),
    ]
  }

  func npxManifestCorruptionCases() -> [Mutator] {
    [
      (
        "bad-package-name",
        { genDir in
          let nm = genDir.appendingPathComponent("payload/node_modules", isDirectory: true)
          try FileManager.default.moveItem(
            at: nm.appendingPathComponent("@scope/codex-acp", isDirectory: true),
            to: nm.appendingPathComponent("BadUpper", isDirectory: true))
          try self.replaceInManifest(
            in: genDir, of: #""packageName" : "@scope/codex-acp""#,
            with: #""packageName" : "BadUpper""#)
          try self.replaceInManifest(
            in: genDir, of: "node_modules/@scope/codex-acp/dist/index.js",
            with: "node_modules/BadUpper/dist/index.js")
        }
      ),
      (
        "forbidden-env",
        {
          try self.replaceInManifest(
            in: $0, of: #""env" : {"#, with: #""env" : { "HTTPS_PROXY" : "http://x""#)
        }
      ),
      (
        "non-normalized-entry",
        {
          try self.replaceInManifest(
            in: $0, of: "node_modules/@scope/codex-acp/dist/index.js",
            with: "./node_modules/@scope/codex-acp/dist/index.js")
        }
      ),
      (
        "prefix-mismatch",
        { genDir in
          let other = genDir.appendingPathComponent("payload/outside/index.js")
          try FileManager.default.createDirectory(
            at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
          try Data("ok".utf8).write(to: other)
          try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: other.path)
          try self.replaceInManifest(
            in: genDir, of: "node_modules/@scope/codex-acp/dist/index.js",
            with: "outside/index.js")
        }
      ),
      (
        "direct-missing-exec-bit",
        { genDir in
          let entry = genDir.appendingPathComponent(
            "payload/node_modules/@scope/codex-acp/dist/index.js")
          try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: entry.path)
        }
      ),
    ]
  }

  func npxSymlinkCorruptionCases() -> [Mutator] {
    [
      (
        "node-modules-symlink",
        { genDir in
          let nm = genDir.appendingPathComponent("payload/node_modules")
          let alt = genDir.appendingPathComponent("payload/alt_nm")
          try FileManager.default.moveItem(at: nm, to: alt)
          try FileManager.default.createSymbolicLink(atPath: nm.path, withDestinationPath: "alt_nm")
        }
      ),
      (
        "scope-symlink",
        { genDir in
          let scope = genDir.appendingPathComponent("payload/node_modules/@scope")
          let alt = genDir.appendingPathComponent("payload/alt_scope")
          try FileManager.default.moveItem(at: scope, to: alt)
          try FileManager.default.createSymbolicLink(
            atPath: scope.path, withDestinationPath: "../alt_scope")
        }
      ),
      (
        "pkg-symlink-inside-payload",
        { genDir in
          let pkg = genDir.appendingPathComponent("payload/node_modules/@scope/codex-acp")
          let alt = genDir.appendingPathComponent("payload/alt_pkg")
          try FileManager.default.moveItem(at: pkg, to: alt)
          try FileManager.default.createSymbolicLink(
            atPath: pkg.path, withDestinationPath: "../../alt_pkg")
        }
      ),
      (
        "sibling-entry-symlink",
        { genDir in
          let entry = genDir.appendingPathComponent(
            "payload/node_modules/@scope/codex-acp/dist/index.js")
          let sib = genDir.appendingPathComponent("payload/node_modules/@scope/other/index.js")
          try FileManager.default.createDirectory(
            at: sib.deletingLastPathComponent(), withIntermediateDirectories: true)
          try Data("ok".utf8).write(to: sib)
          try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sib.path)
          try FileManager.default.removeItem(at: entry)
          try FileManager.default.createSymbolicLink(
            atPath: entry.path, withDestinationPath: "../../other/index.js")
        }
      ),
    ]
  }

  private func padFile(_ url: URL, to size: Int) throws {
    let valid = try Data(contentsOf: url)
    try (valid + Data(repeating: 0x20, count: size - valid.count)).write(to: url)
  }

  private func renameGenerationToLowercase(in kindDir: URL) throws {
    let ptrURL = kindDir.appendingPathComponent("current.json")
    let pointer = try JSONDecoder().decode(
      HarnessAdapterCurrentPointer.self, from: Data(contentsOf: ptrURL))
    let versions = kindDir.appendingPathComponent("versions", isDirectory: true)
    let upperDir = versions.appendingPathComponent(pointer.generation, isDirectory: true)
    let tmpDir = versions.appendingPathComponent("tmp-case-rename", isDirectory: true)
    let lowerName = pointer.generation.lowercased()
    let lowerDir = versions.appendingPathComponent(lowerName, isDirectory: true)
    try FileManager.default.moveItem(at: upperDir, to: tmpDir)
    try FileManager.default.moveItem(at: tmpDir, to: lowerDir)
    try replaceInFile(ptrURL, of: pointer.generation, with: lowerName)
  }

  private func replaceInManifest(in genDir: URL, of target: String, with replacement: String) throws
  {
    try replaceInFile(genDir.appendingPathComponent("manifest.json"), of: target, with: replacement)
  }

  private func replaceInFile(_ url: URL, of target: String, with replacement: String) throws {
    let raw = try String(contentsOf: url, encoding: .utf8)
    XCTAssertTrue(raw.contains(target), "置換対象が不在 (\(url.lastPathComponent)): \(target)")
    try Data(raw.replacingOccurrences(of: target, with: replacement).utf8).write(to: url)
  }
}
