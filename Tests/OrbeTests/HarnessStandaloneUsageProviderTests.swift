import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未接続の `codex` に対する `initialize` → `quota/status` の最小交換（`HarnessQuotaProbeExchange`）を、実プロセスの
/// Fake ACP で守る。
///
/// 壊れると何が起きるか: 未ログインの `codex` を一時失敗と取り違え、30 秒ごとにアダプタを起動し直す。応答しない
/// アダプタが時間切れ後も残る。アダプタが途中で落ちると取得が上限時間まで返らず「取得中…」が続く。
final class HarnessStandaloneUsageProviderTests: OrbeTestCase {
  private static let codexQuotaJSON =
    #"{"pools":[{"poolId":"codex","state":"available","meters":["#
    + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"},"#
    + #"{"meterId":"secondary","usedPercent":70,"window":"P7D"}]}]}"#

  private func makeProvider(timeout: TimeInterval = 10) -> HarnessStandaloneUsageProvider {
    HarnessStandaloneUsageProvider(
      adapterResolver: HarnessAdapterResolver(
        adaptersFolder: { nil }, pathProvider: { "/usr/bin:/bin" }),
      pathProvider: { "/usr/bin:/bin" },
      timeout: timeout)
  }

  private func fakeCommand(_ arguments: [String]) -> String {
    (["'\(HarnessTestSupport.fakeACPPath)'", "--cli-style", "codex"] + arguments.map { "'\($0)'" })
      .joined(separator: " ")
  }

  private func writeScript(_ name: String, _ body: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return "'\(url.path)'"
  }

  private func probe(
    _ provider: HarnessStandaloneUsageProvider,
    command: String,
    timeout: TimeInterval = HarnessTestSupport.timeout
  ) throws -> HarnessUsageFetchOutcome {
    try HarnessTestSupport.awaitResult(timeout: timeout) {
      await provider.fetchStandaloneQuota(for: .codex, customAdapterCommand: command)
    }
  }

  /// `initialize` で `quota` を広告したアダプタから `quota/status` を受け取り、`codex` の基本枠へ正規化する。
  /// 広告が無い・枠が空のときは確定した未提供になる。
  func testExchangeLoadsQuotaAndTreatsMissingCapabilityOrEmptyPoolsAsUnavailable() throws {
    let provider = makeProvider()
    guard
      case .loaded(let pools, _) = try probe(
        provider, command: fakeCommand(["--quota-json", Self.codexQuotaJSON]))
    else {
      return XCTFail("quota/status の応答を使用量として読む")
    }
    XCTAssertEqual(pools.map(\.id), ["codex"])
    XCTAssertEqual(pools.first?.fiveHour?.usedPercent, 30)
    XCTAssertEqual(pools.first?.weekly?.usedPercent, 70)

    XCTAssertEqual(try probe(provider, command: fakeCommand([])), .unavailable, "quota の広告が無い")
    XCTAssertEqual(
      try probe(provider, command: fakeCommand(["--quota-json", #"{"pools":[]}"#])), .unavailable,
      "枠が空")
  }

  /// 認証要求（`-32000`）・不正要求（`-32600`）・未対応（`-32601`）は確定した未提供、それ以外のエラーは一時失敗に分ける。
  func testErrorCodesSplitIntoUnavailableAndFailed() throws {
    let provider = makeProvider()
    for code in [-32000, -32600, -32601] {
      XCTAssertEqual(
        try probe(provider, command: fakeCommand(["--quota-error", "\(code)"])), .unavailable,
        "\(code) は確定した未提供")
    }
    for code in [-32603, -32003] {
      XCTAssertEqual(
        try probe(provider, command: fakeCommand(["--quota-error", "\(code)"])), .failed,
        "\(code) は一時失敗")
    }
  }

  /// 応答しない `quota/status` は上限時間で一時失敗として返り、アダプタのプロセスを停止する。
  func testTimeoutStopsAndReapsHangingAdapter() throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("adapter.pid").path
    let command = try writeScript(
      "hang.sh",
      "echo $$ > '\(pidFile)'\nexec \(fakeCommand(["--quota-json", Self.codexQuotaJSON, "--quota-hang"])) \"$@\""
    )
    let provider = makeProvider(timeout: 0.5)
    let started = Date()
    XCTAssertEqual(try probe(provider, command: command), .failed)
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "上限時間で打ち切る")
    let pid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(pid), "時間切れのアダプタを停止する")
  }

  /// 応答前にアダプタが終了すると、待機中の要求をすべて解き、上限時間を待たずに一時失敗として返る。
  func testAdapterExitResumesPendingRequestWithoutWaitingForTimeout() throws {
    let command = try writeScript("exit-on-request.sh", "read -r _line\nexit 0")
    let provider = makeProvider(timeout: 30)
    let started = Date()
    XCTAssertEqual(try probe(provider, command: command, timeout: 20), .failed)
    XCTAssertLessThan(Date().timeIntervalSince(started), 10, "終了で待機中の要求が解ける")
  }
}
