import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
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
        ["m": candidates(["low", "high"]), "none": candidates([])], for: kind, startedAt: .now)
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
    runtime.effortCatalog.record(
      .opened(
        source: runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: nil),
        effort: "low"))
    XCTAssertEqual(try setting(.agy, in: untrusted), "low", "agy では CLI を起動しない")

    store.isAdapterMutating = { $0 == .codex }
    XCTAssertNil(try setting(.codex, in: trusted), "アダプタの変更中")
    store.markTerminating()
    XCTAssertNil(try setting(.claude, in: trusted), "アプリの終了中")
  }

  func testCLIDoesNotStartWhenTheFolderLosesTrustWhileItsCommandIsResolved() throws {
    let requests = HarnessRequestLog()
    let isResolving = LockedBox(false)
    let release = DispatchSemaphore(value: 0)
    let resolvePath: @Sendable () -> String = {
      isResolving.set(true)
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    }
    HarnessModelProbeProviderFactory.makeOverride = {
      HarnessStandaloneModelProbeProvider(
        adapterResolver: HarnessAdapterResolver(adaptersFolder: { nil }), pathProvider: resolvePath,
        timeout: 10)
    }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let folder = TestScratch.caseDir.path
    try HarnessEngineTestSupport.trust(folder, in: runtime.configStore)
    let command =
      ([HarnessTestSupport.fakeACPPath] + requests.launchArguments
      + ["--efforts-json", HarnessEffortTestCase.bothModels, "--cli-effort", "high"])
      .map { "'\($0)'" }.joined(separator: " ")

    for isRevoked in [false, true] {
      requests.clear()
      isResolving.set(false)
      let setting = Task { @MainActor in
        await runtime.modelProbeStore.fetchCLIEffort(
          for: .claude, model: HarnessEffortTestCase.large, folder: folder,
          customAdapterCommand: .some(command))
      }
      pumpMain(until: { isResolving.get() }, "コマンドの解決の開始")
      if isRevoked {
        let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: folder))
        XCTAssertTrue(try runtime.configStore.revokeRepositoryTrust(scope: target.scope))
      }
      release.signal()

      let value = try HarnessEngineTestSupport.awaitMain { await setting.value }
      XCTAssertEqual(value, isRevoked ? nil : "high")
      XCTAssertEqual(requests.sent, isRevoked ? [] : ["initialize", "session/options"])
    }
  }

  func testOlderEffortReportAfterAnotherCommandOnlySuppliesDescriptions() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let commands = HarnessAgyConversationCommands()
    let a = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.first)
    let b = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.second)
    let first = ContinuousClock.now
    catalog.recordFetched(["x": candidates(["low"])], for: .agy, startedAt: .now, source: a)
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: "x",
      source: .init(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { "" }, probeSource: { _ in a }),
      localization: LocalizationStore(language: .ja))
    catalog.record(
      .reported(
        kind: .agy, model: "x", effort: reported([("high", nil)]),
        connectedAt: .now, source: a))
    catalog.recordFetched(["x": candidates(["medium"])], for: .agy, startedAt: .now, source: b)
    catalog.record(
      .reported(
        kind: .agy, model: "x", effort: reported([("low", nil), ("high", "詳細")]),
        connectedAt: first, source: a))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    XCTAssertEqual(editor.content.rows.first { $0.value == "high" }?.detail, "詳細")
    XCTAssertEqual(catalog.candidates(for: b, model: "x"), candidates(["medium"]))
  }
}
