import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ACP `usage_update`・`_meta["_claude/rateLimit"]`・`quota/status` と `agy usage --json` の復号、および 3 CLI の
/// 枠グループ正規化・代表枠選択・失効判定を守る。
///
/// 壊れると何が起きるか: 途中更新や不正値でコンテキスト表示が消える・跳ねる。従量課金枠や空メーターが使用率として
/// 表示される。`agy` だけ使用率の向きが逆になる。`quota/status` と `_claude/rateLimit` が別プールに分かれて重複する。
/// リセット後の古い使用率で警告が出る。
final class HarnessUsageDecodeTests: OrbeTestCase {
  func json(_ text: String) throws -> HarnessJSONValue {
    try XCTUnwrap(HarnessJSONValue.parse(line: Data(text.utf8)))
  }

  private func usageUpdate(_ text: String) throws -> HarnessACPUsageUpdate? {
    let params = try json(#"{"sessionId":"x","update":\#(text)}"#)
    guard case .usageUpdate(let update)? = HarnessACPDecode.sessionUpdate(params) else {
      return nil
    }
    return update
  }

  /// `numberValue` は整数・有限小数を読み、真偽値は読まない（JSON の `1` と `true` を混同しない）。
  func testNumberValueReadsIntAndDoubleButNotBool() throws {
    XCTAssertEqual(HarnessJSONValue.int(1).numberValue, 1)
    XCTAssertEqual(HarnessJSONValue.double(0.25).numberValue, 0.25)
    XCTAssertNil(HarnessJSONValue.bool(true).numberValue)
    XCTAssertNil(HarnessJSONValue.string("1").numberValue)
  }

  /// 各項目を独立に検証する: 不正なコンテキスト数値は捨ててもコスト・`_claude/rateLimit` は残し、全項目が無効なら更新自体を返さない。
  func testUsageUpdateValidatesEachFieldIndependently() throws {
    let full = try XCTUnwrap(
      usageUpdate(
        #"{"sessionUpdate":"usage_update","used":1200,"size":200000,"cost":{"amount":0.5,"currency":"USD"}}"#
      ))
    XCTAssertEqual(full.used, 1200)
    XCTAssertEqual(full.size, 200_000)
    XCTAssertEqual(full.cost, HarnessACPCost(amount: 0.5, currency: "USD"))

    let zeroSize = try XCTUnwrap(
      usageUpdate(
        #"{"sessionUpdate":"usage_update","used":10,"size":0,"cost":{"amount":1,"currency":"USD"}}"#
      ))
    XCTAssertNil(zeroSize.used, "size <= 0 はコンテキスト数値として採用しない")
    XCTAssertNil(zeroSize.size)
    XCTAssertEqual(zeroSize.cost?.amount, 1, "整数のコストも読む")

    XCTAssertNil(
      try usageUpdate(
        #"{"sessionUpdate":"usage_update","used":-1,"size":10,"cost":{"amount":-2,"currency":"USD"}}"#
      ),
      "負数のコンテキスト・負のコストだけなら更新自体を返さない")
    XCTAssertNil(
      try usageUpdate(
        #"{"sessionUpdate":"usage_update","used":1,"size":10,"cost":{"amount":1,"currency":""}}"#
      )?.cost,
      "通貨が空のコストは採用しない")
  }

  /// `_claude/rateLimit` は状態・使用割合・リセット時刻（Unix 秒）を復号し、全項目が無い空オブジェクトは無視する。
  func testClaudeRateLimitDecodesStatusUtilizationAndReset() throws {
    let update = try XCTUnwrap(
      usageUpdate(
        #"{"sessionUpdate":"usage_update","used":0,"size":0,"_meta":{"_claude/rateLimit":"#
          + #"{"status":"allowed_warning","rateLimitType":"five_hour","utilization":0.8,"#
          + #""resetsAt":1800000000}}}"#
      ))
    XCTAssertNil(update.used)
    XCTAssertEqual(
      update.claudeRateLimit,
      HarnessACPClaudeRateLimit(
        rateLimitType: "five_hour", status: .warning, utilization: 0.8,
        resetsAt: Date(timeIntervalSince1970: 1_800_000_000)))
    XCTAssertNil(
      try usageUpdate(#"{"sessionUpdate":"usage_update","_meta":{"_claude/rateLimit":{}}}"#))
    let rejected = try XCTUnwrap(
      usageUpdate(
        #"{"sessionUpdate":"usage_update","_meta":{"_claude/rateLimit":{"status":"rejected"}}}"#))
    XCTAssertEqual(rejected.claudeRateLimit?.status, .exceeded)
  }

  /// `-32003` の `error.data` は `claude` の `rateLimit` を読み、エラー本体にリセット時刻が無ければ
  /// `rateLimit` の値で補う。本体のリセット時刻があればそちらを使う。
  func testQuotaExceededDataReadsRateLimitAndFillsReset() throws {
    let data = HarnessACPDecode.quotaExceededData(
      from: try json(
        #"{"rateLimit":{"status":"rejected","rateLimitType":"seven_day_opus","#
          + #""utilization":1,"resetsAt":1800000000}}"#))
    XCTAssertNil(data.poolId)
    XCTAssertNil(data.meterId)
    XCTAssertEqual(
      data.rateLimit,
      HarnessACPClaudeRateLimit(
        rateLimitType: "seven_day_opus", status: .exceeded, utilization: 1,
        resetsAt: Date(timeIntervalSince1970: 1_800_000_000)))
    XCTAssertEqual(data.resetsAt, Date(timeIntervalSince1970: 1_800_000_000))

    let explicit = HarnessACPDecode.quotaExceededData(
      from: try json(
        #"{"resetsAt":"2027-01-15T08:00:00Z","rateLimit":{"resetsAt":1800000000}}"#))
    XCTAssertEqual(explicit.resetsAt, HarnessACPDecode.rfc3339Date("2027-01-15T08:00:00Z"))
  }

  /// `quota/status` は `pools` 配列を必須とし、ID の無いプール・メーターを捨て、未知の状態を `.unavailable` に寄せ、
  /// RFC 3339 の小数秒あり・なしの双方を読む。
  func testQuotaStatusDecodesPoolsMetersAndStates() throws {
    XCTAssertNil(HarnessACPDecode.quotaStatus(try json(#"{"pools":{}}"#)))
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try json(
          #"{"pools":[{"poolId":"codex","state":"available","meters":[{"meterId":"primary","#
            + #""usedPercent":25,"window":"PT5H","resetsAt":"2026-12-20T21:00:00.000Z"},"#
            + #"{"usedPercent":1}]},{"poolId":"x","state":"mystery","meters":[]},{"meters":[]}]}"#
        )))
    XCTAssertEqual(status.pools.map(\.poolId), ["codex", "x"])
    XCTAssertEqual(status.pools[1].state, .unavailable, "未知の状態は ACP 仕様どおり unavailable")
    let meter = try XCTUnwrap(status.pools[0].meters.first)
    XCTAssertEqual(status.pools[0].meters.count, 1)
    XCTAssertEqual(meter.usedPercent, 25)
    XCTAssertEqual(meter.window, "PT5H")
    XCTAssertEqual(meter.resetsAt, HarnessACPDecode.rfc3339Date("2026-12-20T21:00:00Z"))
    XCTAssertNotNil(HarnessACPDecode.rfc3339Date("2026-12-20T05:59:03Z"))
  }

  /// 正規化: 利用不可プール・従量課金枠・空メーターを除き、基本枠はラベルを外し、使用率をそのまま 0...1 で持つ。
  func testACPNormalizationDropsUnavailableNonPlanAndEmptyMeters() throws {
    let status = HarnessACPQuotaStatus(pools: [
      pool("plan", label: "Plan", meters: [meter("five_hour", 40), meter("seven_day", 130)]),
      pool("seven_day_opus", label: "Opus weekly", meters: [meter("x", 10, window: "P7D")]),
      pool("extra_usage", meters: [meter("five_hour", 10)]),
      pool("gone", state: .unavailable, meters: [meter("five_hour", 10)]),
      pool("empty", meters: [meter("five_hour", nil)]),
      pool("blocked", state: .exhausted, meters: [meter("five_hour", nil)]),
    ])
    let pools = HarnessQuotaPool.from(acpStatus: status, kind: .claude)
    XCTAssertEqual(pools.map(\.id), ["plan", "seven_day_opus", "blocked"])
    XCTAssertNil(pools[0].label, "基本枠は表示注記を持たない")
    XCTAssertEqual(pools[0].fiveHour?.usedFraction ?? -1, 0.4, accuracy: 1e-9)
    XCTAssertEqual(pools[0].weekly?.usedFraction, 1, "上限超過は 1 へクランプ")
    XCTAssertEqual(pools[1].label, "Opus weekly")
    XCTAssertEqual(pools[2].fiveHour?.status, .exceeded, "枯渇プールの空メーターは exceeded")
    XCTAssertNil(pools[2].fiveHour?.usedFraction)
  }

  /// `codex` は `window` 省略時だけ `primary` / `secondary` を 5 時間枠・週間枠とみなす。
  func testCodexMeterClassificationFallsBackToMeterIds() {
    let status = HarnessACPQuotaStatus(pools: [
      pool(
        "codex",
        meters: [meter("primary", 10, window: nil), meter("secondary", 50, window: nil)]),
      pool("gpt-5", label: "GPT-5", meters: [meter("primary", 10, window: "P30D")]),
    ])
    let pools = HarnessQuotaPool.from(acpStatus: status, kind: .codex)
    XCTAssertEqual(pools.map(\.id), ["codex"], "未知の期間しか持たない枠は採用しない")
    XCTAssertEqual(pools[0].fiveHour?.usedPercent, 10)
    XCTAssertEqual(pools[0].weekly?.usedPercent, 50)
  }

  /// `_claude/rateLimit` の枠種別は `quota/status` と同じプール ID へ写り、他方の枠・他プールを保持して上書きする。
  func testClaudeRateLimitPatchSharesPoolIdsWithQuotaStatus() throws {
    XCTAssertEqual(HarnessQuotaPool.claudePoolDescriptor(for: "five_hour")?.poolId, "plan")
    XCTAssertEqual(
      HarnessQuotaPool.claudePoolDescriptor(for: "seven_day_overage_included")?.meter,
      .weeklyOverageIncluded)
    XCTAssertEqual(
      HarnessQuotaPool.claudePoolDescriptor(for: "seven_day_sonnet"),
      .init(poolId: "seven_day_sonnet", label: "Sonnet weekly", meter: .weekly))
    XCTAssertNil(HarnessQuotaPool.claudePoolDescriptor(for: "overage"))

    let base = HarnessQuotaPool.from(
      acpStatus: HarnessACPQuotaStatus(pools: [pool("plan", meters: [meter("seven_day", 20)])]),
      kind: .claude)
    let patched = try XCTUnwrap(
      HarnessQuotaPool.applyingClaudeRateLimit(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: .ok, utilization: 0.3, resetsAt: nil),
        to: base))
    XCTAssertEqual(patched.map(\.id), ["plan"], "同じプールへ合成し重複させない")
    XCTAssertEqual(
      patched[0].fiveHour?.usedFraction ?? -1, 0.3, accuracy: 1e-9, "utilization は反転しない")
    XCTAssertEqual(patched[0].weekly?.usedPercent, 20, "他方の枠を保持する")
    XCTAssertNil(
      HarnessQuotaPool.applyingClaudeRateLimit(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: nil, utilization: nil, resetsAt: nil),
        to: base),
      "使用率も超過状態も無い計測値は適用しない")
  }

  /// 5 時間枠・週間枠は独立に省略でき、リセット時刻を過ぎた枠だけを失効させる。
  func testWindowsAreIndependentAndExpireAtReset() {
    let now = Date(timeIntervalSince1970: 1_000)
    let pool = HarnessQuotaPool(
      id: "plan", label: nil,
      fiveHour: HarnessQuotaWindow(
        usedFraction: 0.5, resetsAt: Date(timeIntervalSince1970: 900), status: nil),
      weekly: HarnessQuotaWindow(
        usedFraction: 0.9, resetsAt: Date(timeIntervalSince1970: 2_000), status: nil))
    let quota = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: [pool], updatedAt: now, isRefreshing: false)
    XCTAssertTrue(quota.hasExpiredWindow(at: now))
    let active = quota.activePools(at: now)
    XCTAssertNil(active.first?.fiveHour)
    XCTAssertEqual(active.first?.weekly?.usedPercent, 90)
    XCTAssertTrue(quota.activePools(at: Date(timeIntervalSince1970: 3_000)).isEmpty)
    XCTAssertNil(HarnessQuotaWindow(usedFraction: .nan, resetsAt: nil, status: .warning))
  }

  /// 代表枠: `claude` は基本枠、`codex` はモデル ID の `[...]` を除いた一致 → 基本枠、`agy` はモデル系統の枠グループ。
  func testPrimaryPoolSelectionPerCLI() {
    let window = HarnessQuotaWindow(usedFraction: 0.5, resetsAt: nil, status: nil)
    func pools(_ ids: [(String, String?)]) -> [HarnessQuotaPool] {
      ids.map { HarnessQuotaPool(id: $0.0, label: $0.1, fiveHour: window, weekly: nil) }
    }
    let claude = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: pools([("seven_day_opus", nil), ("plan", nil)]),
      updatedAt: nil, isRefreshing: false)
    XCTAssertEqual(claude.primaryPool(forModel: "claude-opus")?.id, "plan")

    let codex = HarnessCLIQuota(
      kind: .codex, state: .loaded, pools: pools([("codex", nil), ("gpt-5.2", nil)]),
      updatedAt: nil, isRefreshing: false)
    XCTAssertEqual(codex.primaryPool(forModel: "gpt-5.2[high]")?.id, "gpt-5.2")
    XCTAssertEqual(codex.primaryPool(forModel: "other")?.id, "codex")

    let agy = HarnessCLIQuota(
      kind: .agy, state: .loaded,
      pools: pools([("gemini", "Gemini Models"), ("3p", "Claude and GPT models")]),
      updatedAt: nil, isRefreshing: false)
    XCTAssertEqual(agy.primaryPool(forModel: "claude-sonnet-4")?.id, "3p")
    XCTAssertEqual(agy.primaryPool(forModel: "o3")?.id, "3p")
    XCTAssertEqual(agy.primaryPool(forModel: "gemini-3-pro")?.id, "gemini")
    XCTAssertEqual(agy.primaryPool()?.id, "gemini")
  }

  /// `agy usage --json` の全グループを解析し、残り割合を使用率へ反転する（未消費時のリセット時刻省略・整数 `1`・
  /// 範囲外の値も 0...1 に収める）。
  func testAgyUsageParsesAllGroups() throws {
    let raw = #"""
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1},
      {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.121,"reset_time":"2026-12-20T05:59:03Z"}]},
      {"name":"Claude and GPT models","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":0.858},
      {"id":"3p-weekly","window":"weekly","remaining_fraction":1.4}]}]}}}
      """#
    guard case .pools(let pools) = HarnessAgyUsageParse.parse(Data(raw.utf8)) else {
      return XCTFail("SUCCESS 応答を解析できない")
    }
    XCTAssertEqual(pools.map(\.id), ["gemini", "3p"])
    XCTAssertEqual(pools[0].label, "Gemini Models")
    XCTAssertEqual(pools[0].fiveHour?.usedPercent, 0, "残り 1 は使用 0%")
    XCTAssertEqual(pools[0].weekly?.usedPercent, 88, "残り 0.121 は使用 88%")
    XCTAssertNil(pools[0].fiveHour?.resetsAt)
    XCTAssertNotNil(pools[0].weekly?.resetsAt)
    XCTAssertEqual(pools[1].fiveHour?.usedPercent, 14, "残り 0.858 は使用 14%")
    XCTAssertEqual(pools[1].weekly?.usedFraction, 0, "1 を超える残り割合は使用 0 へクランプ")
    XCTAssertEqual(
      HarnessAgyUsageParse.parse(Data(#"{"status":"UNAUTHENTICATED"}"#.utf8)), .unavailable)
    XCTAssertEqual(HarnessAgyUsageParse.parse(Data("not json".utf8)), .malformed)
  }

  /// `agy` の終了分類: 正常終了は解析結果、非ゼロ終了は明示ステータスだけ利用不可、起動不能（ENOENT）は利用不可。
  func testAgyOutcomeClassification() {
    func outcome(_ ending: BackgroundProcess.Ending, _ stdout: String) -> BackgroundProcess.Outcome
    {
      BackgroundProcess.Outcome(
        ending: ending, stdout: .init(data: Data(stdout.utf8), truncated: false),
        stderr: .init(), droppedLines: 0)
    }
    let empty = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(outcome(.exited(0), empty)), .unavailable)
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(outcome(.exited(0), "{")), .failed)
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(
        outcome(.exited(1), #"{"status":"NOT_LOGGED_IN"}"#)),
      .unavailable)
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(outcome(.exited(1), "")), .failed)
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(outcome(.launchFailed(ENOENT), "")),
      .unavailable)
    XCTAssertEqual(
      HarnessStandaloneUsageProvider.classifyAgyOutcome(outcome(.limited(.elapsed), "")), .failed)
  }

  /// コンテキスト使用率は 0...1 へクランプし、上限 0 は 0% として扱う。
  func testContextUsageFractionClamps() {
    let over = HarnessContextUsage(usedTokens: 300, contextWindowSize: 200, cost: nil)
    XCTAssertEqual(over.usageFraction, 1)
    XCTAssertEqual(over.usagePercent, 100)
    let half = HarnessContextUsage(usedTokens: 1, contextWindowSize: 3, cost: nil)
    XCTAssertEqual(half.usagePercent, 33)
    XCTAssertEqual(
      HarnessContextUsage(usedTokens: 5, contextWindowSize: 0, cost: nil).usageFraction, 0)
  }

  func pool(
    _ id: String,
    label: String? = nil,
    state: HarnessQuotaPoolState? = .available,
    meters: [HarnessACPQuotaMeter]
  ) -> HarnessACPQuotaPool {
    HarnessACPQuotaPool(poolId: id, label: label, description: nil, state: state, meters: meters)
  }

  func meter(
    _ id: String,
    _ usedPercent: Double?,
    window: String? = nil
  ) -> HarnessACPQuotaMeter {
    HarnessACPQuotaMeter(
      meterId: id, label: nil, usedPercent: usedPercent, window: window, resetsAt: nil, status: nil)
  }
}
