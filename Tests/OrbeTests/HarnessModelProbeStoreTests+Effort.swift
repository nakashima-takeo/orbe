import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testConnectionsAndFetchesCompleteEachOthersEffortCandidates() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    catalog.recordFetched(
      [
        "a": candidates(["low", "high"], recommended: "low"),
        "b": candidates(["high"], recommended: "high"),
      ], for: .codex)

    catalog.record(
      .reported(kind: .codex, model: "a", effort: reported([("low", "速い"), ("max", nil)])))
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "max"], details: ["low": "速い"], recommended: "low"),
      "接続の報告は選択肢と説明を更新し、推奨値を保つ")
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "b"), candidates(["high"], recommended: "high"))

    catalog.recordFetched(["a": candidates(["low", "ultra"], recommended: "ultra")], for: .codex)
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "ultra"], details: ["low": "速い"], recommended: "ultra"),
      "取得は選択肢と推奨値を更新し、説明を保つ")

    catalog.record(
      .reported(kind: .claude, model: "c", effort: reported([("default", nil), ("high", nil)])))
    XCTAssertEqual(
      catalog.candidates(for: .claude, model: "c"), candidates(["high"], isFetched: false),
      "claude の default は送っても CLI の設定へ戻らないので選ばせない")

    XCTAssertEqual(
      HarnessEffortCatalog(store: runtime.conversationStore).candidates, catalog.candidates)
  }

  func testCLISettingIsReadOnlyWhereTheCLIMayBeLaunched() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    provider.cliEfforts.set(["m": "high", "none": "high"])
    let folders = try ["trusted", "untrusted"].map { name in
      let folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder.path
    }
    let (trusted, untrusted) = (folders[0], folders[1])
    try HarnessEngineTestSupport.trust(trusted, in: runtime.configStore)
    for kind in HarnessAgentKind.allCases {
      runtime.effortCatalog.recordFetched(
        ["m": candidates(["low", "high"]), "none": candidates([])], for: kind)
    }
    func setting(_ kind: HarnessAgentKind, _ model: String = "m", in folder: String) throws
      -> String?
    {
      try HarnessEngineTestSupport.awaitMain {
        await store.fetchCLIEffort(for: kind, model: model, folder: folder)
      }
    }

    XCTAssertEqual(try setting(.claude, in: trusted), "high")
    XCTAssertNil(try setting(.claude, in: untrusted))
    XCTAssertNil(try setting(.claude, "none", in: trusted), "effort を変えられないモデル")
    XCTAssertNil(try setting(.agy, in: trusted), "agy は会話を開くまで分からない")
    runtime.effortCatalog.record(.opened(kind: .agy, effort: "low"))
    XCTAssertEqual(try setting(.agy, in: untrusted), "low", "agy では CLI を起動しない")

    store.isAdapterMutating = { $0 == .codex }
    XCTAssertNil(try setting(.codex, in: trusted), "アダプタの変更中")
    store.markTerminating()
    XCTAssertNil(try setting(.claude, in: trusted), "アプリの終了中")
  }

  private func reported(_ values: [(value: String, detail: String?)]) -> HarnessReportedEffort? {
    HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "effort", category: "thought_level", currentValue: values[0].value,
        options: values.map {
          HarnessACPSelectOption(value: $0.value, name: $0.value, description: $0.detail)
        })
    ])
  }

  private func candidates(
    _ values: [String], details: [String: String] = [:], recommended: String? = nil,
    isFetched: Bool = true
  ) -> HarnessEffortCandidates {
    HarnessEffortCandidates(
      options: values.map { HarnessEffortOption(value: $0, detail: details[$0]) },
      recommended: recommended, isFetched: isFetched)
  }
}
