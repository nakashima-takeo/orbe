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

  /// `binary` キー存在時の型不正・検証失敗は同一エントリの `npx` へフォールバックせず拒否する。
  /// 有効な `binary` 辞書に対象プラットフォームキーが不在のときのみ `npx` を採用する。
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
    let fallbackJSON = """
      {"agents": [
        {
          "id": "codex-acp",
          "version": "2.0.0",
          "distribution": {
            "binary": {"linux-x86_64": \(linuxBin)},
            "npx": {"package": "@openai/codex-acp"}
          }
        },
        {"id": "antigravity-acp", "version": "1.0.0", "distribution": {"uvx": {"package": "agy"}}}
      ]}
      """
    let snap = try HarnessRegistryClient.parse(
      data: Data(fallbackJSON.utf8), targetPlatform: "darwin-aarch64")
    if case .npx(let npx) = snap.entry(for: .codex)?.distribution {
      XCTAssertEqual(npx.pinnedPackage, "@openai/codex-acp@2.0.0")
    } else {
      XCTFail("対象プラットフォーム不在時は npx を選ぶ")
    }
    XCTAssertEqual(snap.result(for: .agy), .failure(.unsupportedDistribution(.agy)))
  }

  /// `npx.package` の明示 `@version` はエントリ版と一致必須、不正指定は拒否。
  /// 非 `arm64`（`targetPlatform == nil`）は `binary` / `npx` とも `.unsupportedPlatform` で拒否する。
  func testNPXPackageSpecValidationAndUnsupportedPlatform() throws {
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
    for raw in ["http://example.com/registry.json", "https://user:pass@example.com/registry.json"] {
      let client = HarnessRegistryClient(registryURL: URL(string: raw)!, transport: transport)
      XCTAssertThrowsError(try HarnessTestSupport.awaitResult { try await client.fetch() }) { err in
        if case .insecureURL = err as? HarnessAdapterError { return }
        XCTFail("expected insecureURL for \(raw), got \(err)")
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
