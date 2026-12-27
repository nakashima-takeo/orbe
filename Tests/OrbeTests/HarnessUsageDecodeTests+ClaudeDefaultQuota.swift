import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageDecodeTests {
  func testSelectOptionDecodeKeepsDescriptionAndNormalizesEmpty() throws {
    let raw = try json(
      #"[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"default","#
        + #""options":[{"value":"default","name":"Default","description":"Opus 4.6 · Most capable"},"#
        + #"{"value":"empty","name":"Empty","description":""},"#
        + #"{"value":"missing","name":"Missing"},"#
        + #"{"value":"nonstring","name":"NonString","description":42},"#
        + #"{"group":"more","name":"More","options":["#
        + #"{"value":"nested","name":"Nested","description":"Sonnet 4.6"},"#
        + #"{"value":"nested-empty","name":"NestedEmpty","description":""}]}]}]"#)
    let options = try XCTUnwrap(
      HarnessACPDecode.configOptions(try XCTUnwrap(raw.arrayValue)).first?.options)
    XCTAssertEqual(
      options,
      [
        HarnessACPSelectOption(
          value: "default", name: "Default", description: "Opus 4.6 · Most capable"),
        HarnessACPSelectOption(value: "empty", name: "Empty", description: nil),
        HarnessACPSelectOption(value: "missing", name: "Missing", description: nil),
        HarnessACPSelectOption(value: "nonstring", name: "NonString", description: nil),
        HarnessACPSelectOption(value: "nested", name: "Nested", description: "Sonnet 4.6"),
        HarnessACPSelectOption(value: "nested-empty", name: "NestedEmpty", description: nil),
      ])

    let update = HarnessACPDecode.sessionUpdate(
      try json(
        #"{"update":{"sessionUpdate":"config_option_update","configOptions":["#
          + #"{"id":"model","type":"select","currentValue":"default","options":["#
          + #"{"value":"default","name":"Default","description":"Sonnet 4.6"}]}]}}"#))
    guard case .configOptionUpdate(let updated) = update else {
      return XCTFail("config_option_update をデコードできない: \(String(describing: update))")
    }
    XCTAssertEqual(updated.first?.options.first?.description, "Sonnet 4.6")
  }

  func testQuotaModelHintsExtractsOnlyClaudeDefaultAndOverridesWhenNonEmpty() {
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [
        HarnessACPSelectOption(
          value: "claude-haiku-4-5", name: "Haiku", description: "Faster than Opus"),
        HarnessACPSelectOption(
          value: "default", name: "Default",
          description: "Opus\u{202E} 4.6\n" + String(repeating: "x", count: 220)),
      ])
    let fromChoice = HarnessQuotaModelHints(claudeChoice: choice)
    XCTAssertEqual(fromChoice.claudeDefaultDescription?.unicodeScalars.count, 200)
    XCTAssertEqual(fromChoice.claudeDefaultDescription?.hasPrefix("Opus 4.6 x"), true)

    let onlyOther = HarnessQuotaModelHints(
      claudeChoice: HarnessModelChoice(
        configId: "model", currentValue: "claude-haiku-4-5",
        options: [
          HarnessACPSelectOption(
            value: "claude-haiku-4-5", name: "Haiku", description: "Faster than Opus")
        ]))
    XCTAssertEqual(onlyOther, .empty, "default 以外の選択肢の description は参照しない")

    XCTAssertEqual(
      HarnessQuotaModelHints(claudeDefaultDescription: "\n\t\u{0007}\u{202E} "), .empty,
      "無害化後に空となる description は nil に正規化する")

    let base = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    XCTAssertEqual(base.overriding(with: nil), base)
    XCTAssertEqual(
      base.overriding(with: HarnessModelChoice(configId: "model", currentValue: "", options: [])),
      base, "空の選択肢配列では元ヒントを保持する")
    XCTAssertEqual(
      base.overriding(
        with: HarnessModelChoice(
          configId: "model", currentValue: "default",
          options: [HarnessACPSelectOption(value: "default", name: "Default", description: nil)])),
      .empty, "非空選択肢で default に description が無ければ古いヒントを消す")
  }

  func testJapaneseDescriptionUsesFirstFamilyForWeeklyQuotaAndReservation() {
    let hints = HarnessQuotaModelHints(claudeDefaultDescription: "Opusを使用（Sonnet との比較）")
    let pools = ["seven_day_sonnet", "seven_day_opus"].map {
      HarnessFallbackFixtures.pool($0, weekly: 10)
    }
    let quota = HarnessFallbackFixtures.quota(.claude, pools: pools)
    XCTAssertEqual(
      quota.applicablePools(forModel: "default", hints: hints).map(\.id), ["seven_day_opus"])
    XCTAssertEqual(
      HarnessQuotaPool.reservedPoolIdsForModel(
        kind: .claude, model: "default", hints: hints, applicablePools: [],
        reservedPools: Set(pools.map { HarnessQuotaPoolKey(kind: .claude, poolId: $0.id) })),
      ["seven_day_opus"])
    let other = HarnessQuotaModelHints(claudeDefaultDescription: "myopusを使用")
    XCTAssertTrue(quota.applicablePools(forModel: "default", hints: other).isEmpty)
  }

  func testClaudeDefaultMatchesModelWeeklyPoolAcrossQuotaAPIs() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6 · Most capable")
    let planPool = HarnessQuotaPool(
      id: "plan", label: nil,
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: now + 3_600, status: nil),
      weekly: HarnessQuotaWindow(usedFraction: 0.3, resetsAt: now + 86_400, status: nil))
    let opusPool = HarnessQuotaPool(
      id: "seven_day_Opus", label: "Opus weekly", fiveHour: nil,
      weekly: HarnessQuotaWindow(usedFraction: 1.0, resetsAt: now + 7_200, status: .exceeded))
    let sonnetPool = HarnessQuotaPool(
      id: "seven_day_sonnet", label: "Sonnet weekly", fiveHour: nil,
      weekly: HarnessQuotaWindow(usedFraction: 0.1, resetsAt: now + 5_000, status: nil))
    let quota = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: [planPool, opusPool, sonnetPool],
      updatedAt: now, isRefreshing: false)

    XCTAssertEqual(
      HarnessQuotaPool.effectiveQuotaModel(kind: .claude, model: "default", hints: hints),
      "opus")
    XCTAssertTrue(
      HarnessQuotaPool.matchesPool(
        kind: .claude, poolId: "seven_day_Opus", model: "default", hints: hints))
    XCTAssertFalse(
      HarnessQuotaPool.matchesPool(
        kind: .claude, poolId: "seven_day_sonnet", model: "default", hints: hints))
    XCTAssertEqual(
      quota.applicablePools(forModel: "default", hints: hints, at: now).map(\.id),
      ["plan", "seven_day_Opus"])
    XCTAssertEqual(quota.primaryPool(forModel: "default", hints: hints, at: now)?.id, "plan")

    let withoutPlan = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: [sonnetPool, opusPool],
      updatedAt: now, isRefreshing: false)
    XCTAssertEqual(
      withoutPlan.primaryPool(forModel: "default", hints: hints, at: now)?.id, "seven_day_Opus",
      "基本枠が無いときは実体モデルの週間枠が代表枠になる")

    let summary = quota.exhaustionSummary(forModel: "default", hints: hints, at: now)
    XCTAssertTrue(summary.isExhausted)
    XCTAssertEqual(summary.exhaustedPools.map(\.id), ["seven_day_Opus"])
    XCTAssertEqual(summary.recoveryAt, now + 7_200)

    let reservedKey = HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_Opus")
    XCTAssertEqual(
      HarnessQuotaPool.reservedPoolIdsForModel(
        kind: .claude, model: "default", hints: hints, applicablePools: [],
        reservedPools: [reservedKey]),
      ["seven_day_Opus"], "利用枠未取得でも実体モデルの温存枠が効く")
  }

  func testClaudeDefaultRuntimeOverageRejectionScopesModelWeeklyPool() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6 · Most capable")
    let planPool = HarnessQuotaPool(
      id: "plan", label: nil,
      fiveHour: HarnessQuotaWindow(usedFraction: 0.2, resetsAt: now + 3_600, status: nil),
      weekly: HarnessQuotaWindow(usedFraction: 0.3, resetsAt: now + 86_400, status: nil))
    let opusPool = HarnessQuotaPool(
      id: "seven_day_Opus", label: "Opus weekly", fiveHour: nil,
      weekly: HarnessQuotaWindow(usedFraction: 1.0, resetsAt: now + 7_200, status: .exceeded))
    let quota = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: [planPool, opusPool],
      updatedAt: now, isRefreshing: false)

    let overageDetail = HarnessTurnQuotaExceeded(
      poolId: nil, meterId: nil, resetsAt: nil,
      rateLimit: HarnessACPClaudeRateLimit(
        rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil),
      source: .acpError)
    let patched = try XCTUnwrap(
      quota.applyingRuntimeExceeded(overageDetail, model: "default", hints: hints, at: now))
    XCTAssertEqual(
      patched.overage?.runtimeRejection?.scopedPoolIds, ["plan", "seven_day_Opus"])
    let patchedQuota = HarnessCLIQuota(
      kind: .claude, state: .loaded, pools: patched.pools, updatedAt: now, isRefreshing: false,
      overage: patched.overage)
    XCTAssertTrue(
      patchedQuota.isRuntimeOverageRejectionActive(forModel: "default", hints: hints, at: now))
    XCTAssertTrue(
      patchedQuota.isRuntimeOverageRejectionActive(
        forModel: "claude-opus-4-6", hints: .empty, at: now))
    XCTAssertFalse(
      patchedQuota.isRuntimeOverageRejectionActive(
        forModel: "claude-sonnet-4-6", hints: hints, at: now))
    XCTAssertFalse(
      patchedQuota.isRuntimeOverageRejectionActive(forModel: "default", hints: .empty, at: now))
  }

  func testClaudeDefaultHintDoesNotApplyOutsideClaudeDefault() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let opusHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    let haikuHints = HarnessQuotaModelHints(claudeDefaultDescription: "Haiku 4.5")
    let w = HarnessQuotaWindow(usedFraction: 0.4, resetsAt: now + 3_600, status: nil)
    let claude = HarnessCLIQuota(
      kind: .claude, state: .loaded,
      pools: [
        HarnessQuotaPool(id: "plan", label: nil, fiveHour: w, weekly: nil),
        HarnessQuotaPool(id: "seven_day_opus", label: "Opus", fiveHour: nil, weekly: w),
      ],
      updatedAt: now, isRefreshing: false)
    let reservedOpus: Set<HarnessQuotaPoolKey> = [
      HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")
    ]

    XCTAssertEqual(
      claude.applicablePools(forModel: "default", hints: .empty, at: now).map(\.id), ["plan"],
      "description が無いときは基本枠のみ")
    XCTAssertEqual(
      claude.applicablePools(forModel: "default", hints: haikuHints, at: now).map(\.id), ["plan"],
      "一致プールが無いときは基本枠のみ")
    XCTAssertEqual(
      claude.applicablePools(forModel: nil, hints: opusHints, at: now).map(\.id), ["plan"],
      "モデル未指定（CLI 既定 nil）にはヒントを適用しない")
    XCTAssertEqual(
      HarnessQuotaPool.reservedPoolIdsForModel(
        kind: .claude, model: nil, hints: opusHints, applicablePools: [],
        reservedPools: reservedOpus),
      [], "モデル未指定にはモデル別週間枠の温存を適用しない")
    XCTAssertEqual(
      claude.applicablePools(forModel: "claude-sonnet-4-6", hints: opusHints, at: now).map(\.id),
      ["plan"], "default 以外の明示モデルにはヒントを適用しない")

    let agyHints = HarnessQuotaModelHints(claudeDefaultDescription: "claude-opus-4-6")
    let agy = HarnessCLIQuota(
      kind: .agy, state: .loaded,
      pools: [
        HarnessQuotaPool(id: "gemini", label: "Gemini Models", fiveHour: w, weekly: nil),
        HarnessQuotaPool(id: "3p", label: "Claude and GPT models", fiveHour: w, weekly: nil),
      ],
      updatedAt: now, isRefreshing: false)
    XCTAssertEqual(
      agy.applicablePools(forModel: "default", hints: agyHints, at: now).map(\.id), ["gemini"],
      "agy の default に claude ヒントを混入させない")

    let codex = HarnessCLIQuota(
      kind: .codex, state: .loaded,
      pools: [
        HarnessQuotaPool(id: "codex", label: nil, fiveHour: w, weekly: nil),
        HarnessQuotaPool(id: "opus", label: nil, fiveHour: w, weekly: nil),
      ],
      updatedAt: now, isRefreshing: false)
    XCTAssertEqual(
      codex.applicablePools(forModel: "default", hints: opusHints, at: now).map(\.id), ["codex"],
      "codex の default に claude ヒントを混入させない")
  }
}
