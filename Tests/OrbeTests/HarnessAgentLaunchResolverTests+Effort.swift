import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgentLaunchResolverTests {
  func testEffortOutsideCandidatesIsFetchedAgainBeforeItIsRejected() {
    let options: [HarnessAgentKind: [String]] = [.codex: ["gpt-5.4"]]
    func resolve(
      _ effort: String, known: [String]?, probe: HarnessModelProbeResult? = nil
    ) -> HarnessAgentLaunchResolution {
      self.resolve(
        request(cli: .codex, model: "gpt-5.4", effort: effort, chain: [opus]), options: options,
        fetchedEfforts: known.map { ["gpt-5.4": $0] } ?? [:], probe: probe)
    }
    func unavailable(_ effort: String, selectable: [String]) -> HarnessAgentLaunchResolution {
      .explicitEffortUnavailable(
        HarnessUnavailableEffort(
          kind: .codex, model: "gpt-5.4", effort: effort, selectable: selectable))
    }
    let fetchAgain = HarnessAgentLaunchResolution.needsModelProbe(kind: .codex, condition: .always)
    let launched = specified(.codex, "gpt-5.4", effort: choice("max", for: gpt))

    XCTAssertEqual(resolve("max", known: ["low", "max"]), launched)
    XCTAssertEqual(resolve("max", known: nil), launched, "候補が未取得なら接続後の確認に任せる")
    XCTAssertEqual(resolve("max", known: ["low"]), fetchAgain)
    XCTAssertEqual(resolve("max", known: []), fetchAgain)
    func fetched(_ values: [String]?) -> HarnessModelProbeResult {
      .fetched(
        .init(
          configId: "model", currentValue: "gpt-5.4",
          options: [.init(value: "gpt-5.4", name: "GPT")]),
        efforts: values.map { values in
          [
            "gpt-5.4": HarnessEffortCandidates(
              options: values.map { HarnessEffortOption(value: $0, detail: nil) },
              recommended: nil, isFetched: true)
          ]
        } ?? [:])
    }
    XCTAssertEqual(resolve("max", known: ["low"], probe: fetched(["low", "max"])), launched)
    XCTAssertEqual(resolve("max", known: ["low"], probe: fetched(nil)), launched)
    XCTAssertEqual(
      resolve("max", known: ["low"], probe: .alreadyAvailable(nil, efforts: [:])), launched)
    XCTAssertEqual(
      resolve("max", known: ["max"], probe: fetched(["low"])),
      unavailable("max", selectable: ["low"]))
    XCTAssertEqual(
      resolve("max", known: nil, probe: fetched([])), unavailable("max", selectable: []))
    XCTAssertEqual(
      resolve("max", known: ["low"], probe: .failed("応答がありません。")), launched,
      "取り直せなければ、手元の候補を根拠に拒否しない")
  }

  func testEffortIsCheckedBeforeLaunchOnlyWhenTheProbeAsksTheCommandOfTheConversation() throws {
    let manifest = try HarnessAdapterTestSupport.seedManagedBinary(
      in: TestScratch.caseDir, seed: .init(kind: .agy))
    func resolve(
      _ candidate: HarnessFallbackCandidate, _ source: HarnessAdapterSource
    ) -> HarnessAgentLaunchResolution {
      self.resolve(
        request(
          cli: candidate.kind, model: candidate.model, effort: "max", chain: [candidate],
          policy: Fixture.policy(sources: [candidate.kind: source])),
        fetchedEfforts: [candidate.model: ["low"]])
    }
    let custom = HarnessAdapterSource.custom(command: "adapter-next", answersModelProbe: false)
    let launched = specified(.agy, "gemini-3-pro", effort: choice("max", for: gemini))
    let probe = HarnessAgentLaunchResolution.needsModelProbe(kind: .agy, condition: .always)

    XCTAssertEqual(resolve(gemini, custom), launched)
    XCTAssertEqual(
      resolve(gemini, .custom(command: "env ACCOUNT=a agy acp", answersModelProbe: true)), probe)
    XCTAssertEqual(
      resolve(gemini, .custom(command: "adapter-next --mode acp", answersModelProbe: false)),
      launched)
    XCTAssertEqual(resolve(gemini, .managed(manifest)), probe)
    XCTAssertEqual(resolve(gemini, .shellPATH(executable: "/usr/bin/agy", arguments: [])), probe)
    XCTAssertEqual(
      resolve(gpt, custom), .needsModelProbe(kind: .codex, condition: .always))
  }

  func testClaudeDefaultEffortIsRejectedWithoutFetching() {
    func resolve(
      known: [String: [String]], policy: HarnessFallbackPolicyContext
    ) -> HarnessAgentLaunchResolution {
      self.resolve(
        request(
          cli: .claude, model: "claude-opus-4-6", effort: "default", chain: [opus, gpt],
          policy: policy),
        fetchedEfforts: known)
    }
    func unavailable(selectable: [String]?) -> HarnessAgentLaunchResolution {
      .explicitEffortUnavailable(
        HarnessUnavailableEffort(
          kind: .claude, model: "claude-opus-4-6", effort: "default", selectable: selectable))
    }

    XCTAssertEqual(
      resolve(known: ["claude-opus-4-6": ["low"]], policy: Fixture.policy()),
      unavailable(selectable: ["low"]))
    XCTAssertEqual(resolve(known: [:], policy: Fixture.policy()), unavailable(selectable: nil))
    XCTAssertEqual(
      resolve(known: ["claude-opus-4-6": ["low"]], policy: Fixture.policy(available: [.codex])),
      unavailable(selectable: nil), "使えない CLI の候補は使わない")
  }

  func testEffortIsCheckedBeforeQuotaAndDroppedWhenAnotherTargetIsUsed() {
    let exhausted = Fixture.policy(quotas: [codexExhausted])
    func resolve(_ effort: String, policy: HarnessFallbackPolicyContext)
      -> HarnessAgentLaunchResolution
    {
      self.resolve(
        request(
          cli: .codex, model: "gpt-5.4", effort: effort, chain: [gpt, opus], policy: policy),
        fetchedEfforts: ["gpt-5.4": ["low"]])
    }

    XCTAssertEqual(
      resolve("max", policy: exhausted), .needsModelProbe(kind: .codex, condition: .always),
      "利用枠の上限に達していても、優先順にあるモデルでも、effort を確かめる")
    XCTAssertEqual(
      resolve("low", policy: exhausted),
      fallback(to: opus, from: (.codex, "gpt-5.4"), unusedEffort: choice("low", for: gpt)))
    XCTAssertEqual(
      resolve("max", policy: Fixture.policy(available: [.claude])),
      fallback(to: opus, from: (.codex, "gpt-5.4"), unusedEffort: choice("max", for: gpt)),
      "使えない CLI の effort は候補と照合しない")
  }

  func testInvalidatedEmptyOptionsReprobesOnlyWhenEffortAndProbeSupportExist() {
    let probeable = Fixture.policy(sources: [
      .agy: .custom(command: "env A=1 agy acp", answersModelProbe: true)
    ])
    let unprobeable = Fixture.policy(sources: [
      .agy: .custom(command: "agy-next", answersModelProbe: false)
    ])
    let model = "gemini-3-pro"

    XCTAssertEqual(
      resolve(
        request(cli: .agy, model: model, effort: "low", policy: probeable),
        fetchedEfforts: [model: ["low"]], probe: .invalidated),
      .needsModelProbe(kind: .agy, condition: .always))
    XCTAssertEqual(
      resolve(
        request(cli: .agy, model: model, effort: "low", policy: unprobeable),
        fetchedEfforts: [model: ["low"]], probe: .invalidated),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
    XCTAssertEqual(
      resolve(
        request(cli: .agy, model: model, effort: nil, policy: probeable),
        probe: .invalidated),
      .explicitModelOptionsUnavailable(kind: .agy, requested: model))
  }
}
