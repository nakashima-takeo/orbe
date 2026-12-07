import Foundation
import XCTest

@testable import Orbe

/// 公式 ACP Registry クライアントの個別隔離解析・`binary` 優先（`npx` 無断フォールバック禁止）・
/// `npx` バージョン固定検証・非 `arm64` 拒否・事前 HTTPS 検証を守る。
///
/// 壊れると何が起きるか: 他エージェントの不備で 3 CLI 全体が取得不能になる、
/// `sha256` 欠落や非 HTTPS の `binary` 配布が黙って `npx` へすり替わる、
/// 禁止環境変数や不正パッケージ指定が導入経路へ流入する。
final class HarnessRegistryClientTests: OrbeTestCase {
  private let validSHA = String(repeating: "A1", count: 32)
  private let lowerSHA = String(repeating: "a1", count: 32)

  /// 対象 3 ID を個別 `Result` で隔離し、未知エージェントの不備・`preview` を無視、
  /// メタデータを無害化し、重複・未掲載・不正 SemVer を該当種別のみ失敗にする。
  func testParseIsolatesThreeAgentsIgnoresPreviewAndSanitizesMetadata() throws {
    let snapshot = try HarnessRegistryClient.parse(
      data: Data(sampleMixedRegistryJSON().utf8), targetPlatform: "darwin-aarch64")
    let claude = try XCTUnwrap(snapshot.entry(for: .claude))
    XCTAssertEqual(claude.version, HarnessSemVer(major: 1, minor: 10, patch: 0))
    XCTAssertFalse(claude.name.contains("\n"))
    XCTAssertFalse(try XCTUnwrap(claude.description).contains("\n"))
    XCTAssertEqual(claude.repositoryURL?.absoluteString, "https://github.com/example/claude-acp")
    XCTAssertNil(claude.websiteURL, "非 HTTPS メタ URL は nil")
    XCTAssertNil(claude.licenseURL, "資格情報付きメタ URL は nil")
    if case .binary(let bin) = claude.distribution {
      XCTAssertEqual(bin.sha256, lowerSHA, "sha256 は小文字正規化")
      XCTAssertEqual(bin.cmd, "bin/claude-acp")
      XCTAssertEqual(bin.env["DISABLE_MCP_CONFIG_FILTERING"], "false")
    } else {
      XCTFail("expected binary distribution")
    }

    assertFailure(snapshot.result(for: .codex)) {
      if case .invalidRegistryFormat = $0 { return true }
      return false
    }
    XCTAssertEqual(snapshot.result(for: .agy), .failure(.missingRegistryEntry("antigravity-acp")))

    let dupJSON = """
      {"agents": [
        {"id": "antigravity-acp", "version": "1.0.0", "distribution": {"npx": {"package": "agy"}}},
        {"id": "antigravity-acp", "version": "1.0.1", "distribution": {"npx": {"package": "agy"}}}
      ]}
      """
    let dupSnap = try HarnessRegistryClient.parse(
      data: Data(dupJSON.utf8), targetPlatform: "darwin-aarch64")
    XCTAssertEqual(
      dupSnap.result(for: .agy), .failure(.duplicateRegistryEntry("antigravity-acp")))
  }

  /// `binary` キー存在時は型不正・検証失敗・対象プラットフォーム不在のいずれでも `npx` へフォールバックせず拒否する。
  func testBinaryValidationRejectsWithoutFallbackToNPX() throws {
    for (label, binaryField) in invalidBinarySnippets() {
      let json = """
        {"agents": [{
          "id": "claude-acp",
          "version": "1.0.0",
          "distribution": { \(binaryField), "npx": {"package": "@scope/claude-acp@1.0.0"} }
        }]}
        """
      let snap = try HarnessRegistryClient.parse(
        data: Data(json.utf8), targetPlatform: "darwin-aarch64")
      XCTAssertNil(snap.entry(for: .claude), "\(label): npx へフォールバックしてはならない")
    }

    let linuxBin = binaryObject(archive: "https://e.com/l.zip", sha: lowerSHA, cmd: "c")
    let missingPlatformJSON = """
      {"agents": [
        {
          "id": "codex-acp",
          "version": "2.0.0",
          "distribution": {
            "binary": {"linux-x86_64": \(linuxBin)},
            "npx": {"package": "@openai/codex-acp"}
          }
        },
        {
          "id": "claude-acp",
          "version": "1.0.0",
          "distribution": {
            "binary": {},
            "npx": {"package": "@scope/claude-acp"}
          }
        }
      ]}
      """
    let snap = try HarnessRegistryClient.parse(
      data: Data(missingPlatformJSON.utf8), targetPlatform: "darwin-aarch64")
    assertFailure(snap.result(for: .codex), label: "binary 対象プラットフォーム欠落") {
      if case .unsupportedPlatform = $0 { return true }
      return false
    }
    assertFailure(snap.result(for: .claude), label: "空 binary 辞書") {
      if case .unsupportedPlatform = $0 { return true }
      return false
    }
    let uvxJSON = """
      {"agents": [
        {"id": "antigravity-acp", "version": "1.0.0", "distribution": {"uvx": {"package": "agy"}}}
      ]}
      """
    let uvxSnap = try HarnessRegistryClient.parse(
      data: Data(uvxJSON.utf8), targetPlatform: "darwin-aarch64")
    XCTAssertEqual(uvxSnap.result(for: .agy), .failure(.unsupportedDistribution(.agy)))
  }

  /// `.tar.gz` 受理・末尾 `/` および拡張子のみ URL の拒否（クエリ剥離）・`env` 非文字列キー名の無害化を守る。
  func testArchiveURLFormatAndEnvKeySanitization() throws {
    let tarGzBin = binaryObject(
      archive: "https://e.com/agy.TAR.GZ?v=1", sha: lowerSHA, cmd: "bin/agy")
    let okJSON = """
      {"agents": [{
        "id": "antigravity-acp",
        "version": "1.5.22",
        "distribution": {"binary": {"darwin-aarch64": \(tarGzBin)}}
      }]}
      """
    let okSnap = try HarnessRegistryClient.parse(
      data: Data(okJSON.utf8), targetPlatform: "darwin-aarch64")
    if case .binary(let agyBin) = try XCTUnwrap(okSnap.entry(for: .agy)).distribution {
      XCTAssertEqual(agyBin.archiveURL.absoluteString, "https://e.com/agy.TAR.GZ?v=1")
    } else {
      XCTFail(".tar.gz binary 配布が受理される必要がある")
    }

    for badArchive in [
      "https://e.com/dir.zip/?sig=secret", "https://e.com/dir.tar.gz/?sig=secret",
      "https://e.com/.zip?sig=secret", "https://e.com/.tar.gz?sig=secret",
    ] {
      let binObj = binaryObject(archive: badArchive, sha: lowerSHA, cmd: "a")
      let urlJSON = """
        {"agents": [{
          "id": "antigravity-acp",
          "version": "1.0.0",
          "distribution": {"binary": {"darwin-aarch64": \(binObj)}}
        }]}
        """
      let badSnap = try HarnessRegistryClient.parse(
        data: Data(urlJSON.utf8), targetPlatform: "darwin-aarch64")
      assertFailure(badSnap.result(for: .agy), label: badArchive) { err in
        guard case .invalidRegistryFormat(let detail) = err else { return false }
        return !detail.contains("secret")
      }
    }

    let badEnvBin = binaryObject(
      archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a",
      extra: #""env": {"BAD\n\u202EKEY": 123}"#)
    let badEnvJSON = """
      {"agents": [{
        "id": "claude-acp",
        "version": "1.0.0",
        "distribution": {"binary": {"darwin-aarch64": \(badEnvBin)}}
      }]}
      """
    let badEnvSnap = try HarnessRegistryClient.parse(
      data: Data(badEnvJSON.utf8), targetPlatform: "darwin-aarch64")
    assertFailure(badEnvSnap.result(for: .claude), label: "env 非文字列キー無害化") { err in
      guard case .invalidRegistryFormat(let detail) = err else { return false }
      return !detail.contains("\n") && !detail.contains("\u{202E}")
    }
  }

  /// `binary` なしの `npx` 単独配布の正常解析（`@version` 省略時ピン留め・明示一致・`args`/`env` 保持）、
  /// 不正指定拒否、および非 `arm64`（`targetPlatform == nil`）の `.unsupportedPlatform` 拒否を守る。
  func testNPXPackageSpecValidationAndUnsupportedPlatform() throws {
    try assertValidStandaloneNPXEntries()

    let invalidSpecs = [
      "@openai/codex-acp@1.0.1", "@openai/codex-acp@^1.0.0", "@openai/codex-acp@latest",
      "-evil", "https://example.com/pkg.tgz", "./local-pkg", "@scope/a..b@1.0.0",
    ]
    for spec in invalidSpecs {
      let json = """
        {"agents": [{"id": "codex-acp", "version": "1.0.0",
          "distribution": {"npx": {"package": "\(spec)"}}}]}
        """
      let snap = try HarnessRegistryClient.parse(
        data: Data(json.utf8), targetPlatform: "darwin-aarch64")
      assertFailure(snap.result(for: .codex), label: spec) {
        if case .invalidPackageSpec = $0 { return true }
        return false
      }
    }

    let armBin = binaryObject(archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a")
    let bothJSON = """
      {"agents": [
        {"id": "claude-acp", "version": "1.0.0",
          "distribution": {"binary": {"darwin-aarch64": \(armBin)}}},
        {"id": "codex-acp", "version": "1.0.0",
          "distribution": {"npx": {"package": "@openai/codex-acp@1.0.0"}}}
      ]}
      """
    let nonArm = try HarnessRegistryClient.parse(data: Data(bothJSON.utf8), targetPlatform: nil)
    for kind in [HarnessAgentKind.claude, .codex] {
      assertFailure(nonArm.result(for: kind), label: kind.rawValue) {
        if case .unsupportedPlatform = $0 { return true }
        return false
      }
    }
  }

  /// `fetch()` は `transport` へ渡す前に非 HTTPS / 資格情報付きの `registryURL` を `.insecureURL` で拒否する。
  func testFetchRejectsInsecureRegistryURLBeforeTransport() throws {
    let called = LockedBox(false)
    let transport = StubHarnessAdapterHTTPTransport(fetch: { _, _ in
      called.set(true)
      return Data()
    })
    for raw in [
      "http://example.com/registry.json?token=secret",
      "https://user:pass@example.com/registry.json?token=secret#frag",
    ] {
      let client = HarnessRegistryClient(registryURL: URL(string: raw)!, transport: transport)
      XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await client.fetch() }) { err in
        guard case .insecureURL(let redacted) = err as? HarnessAdapterError else {
          return XCTFail("expected insecureURL for \(raw), got \(err)")
        }
        XCTAssertFalse(redacted.contains("pass"), "資格情報が露出してはならない: \(redacted)")
        XCTAssertFalse(redacted.contains("secret"), "クエリが露出してはならない: \(redacted)")
        XCTAssertFalse(redacted.contains("frag"), "フラグメントが露出してはならない: \(redacted)")
      }
    }
    XCTAssertFalse(called.get(), "事前検証で拒否したため transport は呼ばれない")
  }

  private func sampleMixedRegistryJSON() -> String {
    let bin = binaryObject(
      archive: "https://example.com/claude.zip", sha: validSHA, cmd: "./bin/claude-acp",
      extra: #""args": ["--stdio"], "env": {"SAFE": "ok", "DISABLE_MCP_CONFIG_FILTERING": "false"}"#
    )
    return """
      {
        "version": "1.0.0",
        "extensions": {"ignored": true},
        "agents": [
          {"id": "unknown-broken", "version": "not-semver", "distribution": 123},
          {
            "id": "claude-acp",
            "name": "Claude\\nACP\\tAgent",
            "description": "line1\\r\\nline2",
            "license": "MIT\\nLicense",
            "repository": "https://github.com/example/claude-acp",
            "website": "http://insecure.example.com",
            "license_url": "https://user:pass@example.com/license",
            "version": "1.10.0",
            "preview": {"version": "9.9.9", "distribution": "broken"},
            "distribution": {"binary": {"darwin-aarch64": \(bin)}}
          },
          {"id": "codex-acp", "version": "01.2.3",
            "distribution": {"npx": {"package": "codex-acp"}}}
        ]
      }
      """
  }

  private func invalidBinarySnippets() -> [(String, String)] {
    func wrap(_ obj: String) -> String { #""binary": {"darwin-aarch64": \#(obj)}"# }
    return [
      ("binary が null", #""binary": null"#),
      ("targetPlatform が配列", wrap("[]")),
      ("sha256 欠落", wrap(#"{"archive": "https://e.com/a.zip", "cmd": "a"}"#)),
      ("sha256 桁不足", wrap(binaryObject(archive: "https://e.com/a.zip", sha: "abcd", cmd: "a"))),
      ("非 HTTPS", wrap(binaryObject(archive: "http://e.com/a.zip", sha: lowerSHA, cmd: "a"))),
      (
        "資格情報付き",
        wrap(binaryObject(archive: "https://u:p@e.com/a.zip", sha: lowerSHA, cmd: "a"))
      ),
      (
        "zip/tar.gz 以外",
        wrap(binaryObject(archive: "https://e.com/a.tar.bz2", sha: lowerSHA, cmd: "a"))
      ),
      ("cmd 脱出", wrap(binaryObject(archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "../a"))),
      (
        "禁止 env DYLD_",
        wrap(
          binaryObject(
            archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a",
            extra: #""env": {"dyld_insert_libraries": "/x"}"#))
      ),
      (
        "禁止 env path",
        wrap(
          binaryObject(
            archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a",
            extra: #""env": {"path": "/evil"}"#))
      ),
      (
        "禁止 env pythonpath",
        wrap(
          binaryObject(
            archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a",
            extra: #""env": {"pythonpath": "/x"}"#))
      ),
      (
        "args NUL",
        wrap(
          binaryObject(
            archive: "https://e.com/a.zip", sha: lowerSHA, cmd: "a",
            extra: #""args": ["ok\u0000bad"]"#))
      ),
    ]
  }

  private func binaryObject(
    archive: String, sha: String, cmd: String, extra: String? = nil
  ) -> String {
    let tail = extra.map { ", \($0)" } ?? ""
    return #"{"archive": "\#(archive)", "sha256": "\#(sha)", "cmd": "\#(cmd)"\#(tail)}"#
  }

  private func assertFailure(
    _ result: Result<HarnessRegistryEntry, HarnessAdapterError>,
    label: String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    matches: (HarnessAdapterError) -> Bool
  ) {
    guard case .failure(let error) = result, matches(error) else {
      XCTFail("予期しない結果 (\(label)): \(result)", file: file, line: line)
      return
    }
  }
}

private extension HarnessRegistryClientTests {
  func assertValidStandaloneNPXEntries() throws {
    let validNPXJSON = """
      {"agents": [
        {
          "id": "codex-acp",
          "version": "2.1.0",
          "distribution": {
            "npx": {
              "package": "@openai/codex-acp",
              "args": ["--acp"],
              "env": {"NODE_ENV": "production"}
            }
          }
        },
        {
          "id": "antigravity-acp",
          "version": "1.4.0",
          "distribution": {
            "npx": {
              "package": "antigravity-acp@1.4.0",
              "args": ["--stdio"],
              "env": {"DISABLE_MCP_CONFIG_FILTERING": "true"}
            }
          }
        }
      ]}
      """
    let validSnap = try HarnessRegistryClient.parse(
      data: Data(validNPXJSON.utf8), targetPlatform: "darwin-aarch64")
    XCTAssertEqual(
      try XCTUnwrap(validSnap.entry(for: .codex)).distribution,
      .npx(
        .init(
          packageName: "@openai/codex-acp",
          version: HarnessSemVer(major: 2, minor: 1, patch: 0),
          args: ["--acp"],
          env: ["NODE_ENV": "production"])))
    XCTAssertEqual(
      try XCTUnwrap(validSnap.entry(for: .agy)).distribution,
      .npx(
        .init(
          packageName: "antigravity-acp",
          version: HarnessSemVer(major: 1, minor: 4, patch: 0),
          args: ["--stdio"],
          env: ["DISABLE_MCP_CONFIG_FILTERING": "true"])))
  }
}
