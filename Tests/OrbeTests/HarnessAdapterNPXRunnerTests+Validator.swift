import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessAdapterNPXValidator` の `package.json`・`bin` 解決・`node_modules/<pkg>` 境界・
/// 1 回ラップ・I/O 透過・shebang `env` オプション判定を守る。
extension HarnessAdapterNPXRunnerTests {
  /// `name`/`version` 一致・`bin` 解決・`node_modules/<pkg>` 境界・1 回ラップ（`.invalidInstalledPackage`）・
  /// I/O 透過（`.ioFailure`）・`.node`/`.direct` 判定と `0o100` 補完を一貫検証する。
  func testValidatorVerifiesPackageBinSymlinksAndRuntime() throws {
    let ver = HarnessSemVer(major: 1, minor: 2, patch: 3)

    // unscoped 名一致優先 + .mjs -> .node
    let p1 = try freshPayload("p1")
    try Support.writeNPXPackage(
      in: p1,
      spec: .init(
        name: "@scope/my-cli", version: "1.2.3",
        binJSON: #"{"other":"bin/other.js","my-cli":"bin/main.mjs"}"#, entryPath: "bin/main.mjs"))
    let r1 = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: p1, packageName: "@scope/my-cli", expectedVersion: ver)
    XCTAssertEqual(r1.entryRelativePath, "node_modules/@scope/my-cli/bin/main.mjs")
    XCTAssertEqual(r1.runtime, .node)

    // 1 件辞書 + env オプション付き node shebang -> .node
    let p2 = try freshPayload("p2")
    try Support.writeNPXPackage(
      in: p2,
      spec: .init(
        name: "tool", version: "1.2.3", binJSON: #"{"alias":"bin/run"}"#,
        entryPath: "bin/run", entryBody: "#!/usr/bin/env -u FOO node\nconsole.log(1)\n"))
    XCTAssertEqual(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: p2, packageName: "tool", expectedVersion: ver
      ).runtime, .node)

    // 非 node shebang (0o644) -> .direct かつ 0o100 補完
    let p3 = try freshPayload("p3")
    try Support.writeNPXPackage(
      in: p3,
      spec: .init(
        name: "native-tool", version: "1.2.3", binJSON: #""bin/native""#,
        entryPath: "bin/native", entryBody: "#!/usr/bin/env -u node python3\n", entryMode: 0o644))
    let r3 = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: p3, packageName: "native-tool", expectedVersion: ver)
    XCTAssertEqual(r3.runtime, .direct)
    let nativePath = p3.appendingPathComponent("node_modules/native-tool/bin/native").path
    XCTAssertEqual(access(nativePath, X_OK), 0, ".direct に所有者実行ビットが付与される")

    try assertValidatorRejectionCases(expectedVersion: ver)
    try assertNPXBoundarySymlinkRejections(expectedVersion: ver)
  }

  /// `isNodeShebangLine` が `env` の引数付きオプション・`-S`・`--`・`KEY=VAL` を正しく解釈し、
  /// 引数値としての `node` を誤認しない。
  func testNodeShebangDetectsEnvOptionsWithoutFalsePositives() {
    let accepted = [
      "/usr/local/bin/node",
      "/usr/bin/env node",
      "/usr/bin/env -u FOO node",
      "/usr/bin/env -C /tmp node",
      "/usr/bin/env -P /usr/bin node",
      "/usr/bin/env --unset FOO node",
      "/usr/bin/env --chdir /tmp node",
      "/usr/bin/env -iu FOO node",
      "/usr/bin/env -uFOO node",
      "/usr/bin/env -S \"FOO=1\" node",
      "/usr/bin/env --split-string=node",
      "/usr/bin/env -- node",
      "/usr/bin/env FOO=1 /opt/homebrew/bin/node",
    ]
    for line in accepted {
      XCTAssertTrue(HarnessAdapterNPXValidator.isNodeShebangLine(line), "受理すべき: \(line)")
    }

    let rejected = [
      "/usr/bin/env -u node python3",
      "/usr/bin/env -C node python3",
      "/usr/bin/env -P node python3",
      "/usr/bin/env --unset node python3",
      "/usr/bin/env --chdir node python3",
      "/usr/bin/env -iu node python3",
      "/usr/bin/env -S python3 node",
      "/bin/sh",
      "",
    ]
    for line in rejected {
      XCTAssertFalse(HarnessAdapterNPXValidator.isNodeShebangLine(line), "拒否すべき: \(line)")
    }
  }

  private func assertValidatorRejectionCases(expectedVersion ver: HarnessSemVer) throws {
    let badName = try freshPayload("bad-name")
    try Support.writeNPXPackage(
      in: badName,
      spec: .init(name: "tool", version: "1.2.3", binJSON: #""cli.js""#, entryPath: "cli.js"))
    try Data(#"{"name":"other","version":"1.2.3","bin":"cli.js"}"#.utf8)
      .write(to: badName.appendingPathComponent("node_modules/tool/package.json"))
    expectInvalidPackage(in: badName, packageName: "tool", version: ver, label: "name 不一致")

    let specs: [(String, Support.NPXPackageSpec)] = [
      (
        "version 不一致",
        .init(name: "tool", version: "9.9.9", binJSON: #""cli.js""#, entryPath: "cli.js")
      ),
      (
        "曖昧複数 bin",
        .init(
          name: "tool", version: "1.2.3", binJSON: #"{"a":"a.js","b":"b.js"}"#, entryPath: "a.js")
      ),
      ("空文字 bin", .init(name: "tool", version: "1.2.3", binJSON: #""""#, entryPath: nil)),
      ("空辞書 bin", .init(name: "tool", version: "1.2.3", binJSON: #"{}"#, entryPath: nil)),
      (
        "bin 親脱出",
        .init(name: "tool", version: "1.2.3", binJSON: #""../escape.js""#, entryPath: nil)
      ),
    ]
    for (idx, item) in specs.enumerated() {
      let dir = try freshPayload("bad-spec-\(idx)")
      try Support.writeNPXPackage(in: dir, spec: item.1)
      expectInvalidPackage(in: dir, packageName: "tool", version: ver, label: item.0)
    }

    // package.json 不在（viaSymlink == false で誤った symlink 文言を出さない）
    let noPkg = try freshPayload("no-pkg")
    try FileManager.default.createDirectory(
      at: noPkg.appendingPathComponent("node_modules/tool"), withIntermediateDirectories: true)
    expectInvalidPackage(
      in: noPkg, packageName: "tool", version: ver, label: "package.json 不在",
      forbidSymlinkWord: true)

    for (label, size) in [("0B", 0), ("2MiB 超", 2 * 1024 * 1024 + 1)] {
      let dir = try freshPayload("bad-size-\(size)")
      let pkg = dir.appendingPathComponent("node_modules/tool", isDirectory: true)
      try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
      try Data(repeating: 0x20, count: size).write(to: pkg.appendingPathComponent("package.json"))
      expectInvalidPackage(in: dir, packageName: "tool", version: ver, label: label)
    }

    try assertUnreadablePackageJSONPropagatesIOFailure(expectedVersion: ver)
  }

  private func assertUnreadablePackageJSONPropagatesIOFailure(
    expectedVersion ver: HarnessSemVer
  ) throws {
    guard geteuid() != 0 else { return }
    let noRead = try freshPayload("eacces")
    let pkg = try Support.writeNPXPackage(
      in: noRead,
      spec: .init(name: "tool", version: "1.2.3", binJSON: #""cli.js""#, entryPath: "cli.js"))
    let pkgJSON = pkg.appendingPathComponent("package.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: pkgJSON.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: pkgJSON.path)
    }
    XCTAssertThrowsError(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: noRead, packageName: "tool", expectedVersion: ver)
    ) { err in
      guard case .ioFailure = err as? HarnessAdapterError else {
        return XCTFail("EACCES は ioFailure を期待: \(err)")
      }
    }
  }

  private func assertNPXBoundarySymlinkRejections(expectedVersion ver: HarnessSemVer) throws {
    let escaped = try freshPayload("bad-sym-out")
    let pkgDir = try Support.writeNPXPackage(
      in: escaped,
      spec: .init(name: "tool", version: "1.2.3", binJSON: #""cli.js""#, entryPath: "cli.js"))
    let outside = TestScratch.caseDir.appendingPathComponent("outside-secret.txt")
    try Data("x".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: pkgDir.appendingPathComponent("escape"), withDestinationURL: outside)
    expectInvalidPackage(in: escaped, packageName: "tool", version: ver, label: "payload 外 symlink")

    let sibling = try freshPayload("bad-sym-sibling")
    let sibPkg = try Support.writeNPXPackage(
      in: sibling,
      spec: .init(name: "tool", version: "1.2.3", binJSON: #""cli.js""#, entryPath: nil))
    let otherDir = sibling.appendingPathComponent("node_modules/other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    try Data("console.log(1)\n".utf8).write(to: otherDir.appendingPathComponent("cli.js"))
    try FileManager.default.createSymbolicLink(
      atPath: sibPkg.appendingPathComponent("cli.js").path, withDestinationPath: "../other/cli.js")
    expectInvalidPackage(
      in: sibling, packageName: "tool", version: ver, label: "兄弟パッケージ symlink bin")

    let nmLink = try freshPayload("bad-nm-link")
    let realNM = nmLink.appendingPathComponent("real_nm", isDirectory: true)
    try FileManager.default.createDirectory(at: realNM, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: nmLink.appendingPathComponent("node_modules").path, withDestinationPath: "real_nm")
    expectInvalidPackage(
      in: nmLink, packageName: "tool", version: ver, label: "node_modules symlink")

    let pkgLink = try freshPayload("bad-pkg-link")
    let hidden = pkgLink.appendingPathComponent("hidden", isDirectory: true)
    try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
    try Data(#"{"name":"@s/tool","version":"1.2.3","bin":"cli.js"}"#.utf8)
      .write(to: hidden.appendingPathComponent("package.json"))
    try Data("ok".utf8).write(to: hidden.appendingPathComponent("cli.js"))
    let scopeDir = pkgLink.appendingPathComponent("node_modules/@s", isDirectory: true)
    try FileManager.default.createDirectory(at: scopeDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: scopeDir.appendingPathComponent("tool").path, withDestinationPath: "../../hidden")
    expectInvalidPackage(
      in: pkgLink, packageName: "@s/tool", version: ver, label: "@scope/pkg symlink")
  }

  private func expectInvalidPackage(
    in payloadDir: URL,
    packageName: String,
    version: HarnessSemVer,
    label: String,
    forbidSymlinkWord: Bool = false
  ) {
    XCTAssertThrowsError(
      try HarnessAdapterNPXValidator.validateInstalledPackage(
        in: payloadDir, packageName: packageName, expectedVersion: version),
      label
    ) { err in
      guard case .invalidInstalledPackage(let detail) = err as? HarnessAdapterError else {
        return XCTFail("\(label): invalidInstalledPackage を期待, got \(err)")
      }
      XCTAssertFalse(detail.contains("アーカイブの検証"), "\(label): 二重ラップ禁止: \(detail)")
      if forbidSymlinkWord {
        XCTAssertFalse(detail.contains("シンボリックリンク"), "\(label): 非 symlink 誤文言: \(detail)")
      }
    }
  }
}
