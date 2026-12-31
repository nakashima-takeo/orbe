import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  func testAgyVerificationsIgnorePATHOnlyForResolvedExecutables() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let workspace = UUID()
    let commands: [String?] = [nil, "agy acp"]
    for custom in commands {
      let provider = StubHarnessUsageProvider(resumeOnCancel: false)
      let store = makeStore(provider)
      func verification(_ suffix: String) throws -> Task<HarnessAgyExhaustionVerification, Never> {
        let adapter = try resolver.resolveCommand(
          for: .agy, customCommand: custom, path: "\(bin.path):/\(suffix)")
        provider.agyAdapters.set([custom: adapter])
        let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
        return Task { @MainActor in
          await store.verifyAgyQuotaExhaustion(forModel: nil, workspaceId: workspace, usage: usage)
        }
      }
      let gate = AsyncGate()
      provider.gates.set([gate])
      defer { gate.release() }
      let first = try verification("a")
      pumpMain(until: { gate.hasEntered })
      let limit = pool("gemini", used: 1)
      let exhausted = HarnessFallbackFixtures.verifiedAgyExhaustion(limit)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      XCTAssertEqual(try value(verification("b")), exhausted)
      XCTAssertEqual(gate.wasCancelled, custom == nil)

      provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.1)], overage: nil)])
      gate.release()
      XCTAssertEqual(try value(first), custom == nil ? exhausted : .notExhausted)
      XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools, [limit])
      XCTAssertEqual(provider.callCount, 2)
    }
  }

  func testStandaloneAgyRefreshPreservesQuotaAndExpiryWhenTheExecutableReturns() throws {
    let outcomes: [HarnessUsageFetchOutcome] = [
      .loaded(pools: [pool("gemini", used: 0.1)], overage: nil), .failed,
    ]
    for outcome in outcomes {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let limit = pool("gemini", used: 1)
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      finish(store.refresh(kinds: [.agy]))
      let confirmed = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])

      uptime += 280
      wallClock += 280
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      provider.agyAdapters.set([nil: .init(executable: "/b/agy", arguments: ["acp"])])
      provider.outcomes.set([.agy: outcome])
      let refresh = try XCTUnwrap(store.refreshIfStale(kinds: [.agy]))
      pumpMain(until: { gate.hasEntered })
      provider.agyAdapters.set([nil: Self.agyAdapter])
      gate.release()
      finish(refresh)

      XCTAssertEqual(store.launchQuotas(agyCommand: nil)[.agy], confirmed)
      XCTAssertEqual(store.quota(for: .agy), confirmed)
      XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
      uptime += 21
      finish(try XCTUnwrap(store.refreshIfStale(kinds: [.agy])))
      XCTAssertEqual(provider.callCount, 3)
    }
  }
}
