import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未接続の CLI からのモデル候補取得の書き戻し・合流・アダプタ管理との排他・構成変更での破棄・`agy` の正本の保護を、
/// 本物のランタイムの結線と候補キャッシュ越しに守る。
///
/// 壊れると何が起きるか: 取得した候補が `⌘M` に出ない、失敗が見えないまま取得中に戻る。同じ取得で CLI を何度も
/// 起動する、別 workspace のカスタムコマンドの結果を取り違える。取得中のアダプタが旧世代回収で消える。設定変更前の
/// 古い候補が書き戻される。実接続で得た `agy` の現在モデルと候補が近似の一覧で上書きされる。
@MainActor
final class HarnessModelProbeStoreTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private let provider = StubHarnessModelProbeProvider()

  private func openRuntime() -> HarnessRuntime {
    HarnessModelProbeProviderFactory.makeOverride = { [provider] in provider }
    return HarnessRuntime.open(for: .absentOrEmpty)
  }

  private func choice(_ current: String, _ values: [String]) -> HarnessModelChoice {
    HarnessModelChoice(
      configId: "model", currentValue: current,
      options: values.map { HarnessACPSelectOption(value: $0, name: $0) })
  }

  private func fetch(
    _ runtime: HarnessRuntime,
    _ kind: HarnessAgentKind,
    command: String?? = nil,
    force: Bool = false
  ) -> Task<HarnessModelProbeResult, Never> {
    Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(
        for: kind, customAdapterCommand: command, force: force)
    }
  }

  private func value(_ task: Task<HarnessModelProbeResult, Never>) throws
    -> HarnessModelProbeResult
  {
    try Support.awaitMain { await task.value }
  }

  /// 取得した候補は候補キャッシュへ書き戻し、取得の失敗は CLI ごとの失敗として残す。
  func testFetchedCandidatesAreCachedAndFailureStaysPerKind() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let codex = choice("gpt-5.4", ["gpt-5.4", "gpt-5.2"])
    provider.outcomes.set([
      .codex: .fetched(choice: codex, origin: .acp), .claude: .failed("応答がありません。"),
    ])

    XCTAssertEqual(try value(fetch(runtime, .codex)), .fetched(codex))
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .codex), codex)
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)

    XCTAssertEqual(try value(fetch(runtime, .claude)), .failed("応答がありません。"))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .claude), .failed("応答がありません。"))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .claude))
  }

  /// 取得の失敗は、稼働中の会話から候補が届いたとき、候補があるため取得を見送ったときに解く。
  func testFailureClearsWhenCandidatesArriveOtherwise() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    provider.outcomes.set([.codex: .failed("未ログインです。"), .agy: .failed("応答がありません。")])
    _ = try value(fetch(runtime, .codex))
    _ = try value(fetch(runtime, .agy))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .failed("未ログインです。"))

    runtime.hubRegistry.recordSessionModelChoice(
      HarnessModelChoice(configId: "model", currentValue: "", options: []), for: .codex)
    XCTAssertEqual(
      runtime.modelProbeStore.status(for: .codex), .failed("未ログインです。"), "候補が空なら解かない")
    runtime.hubRegistry.recordSessionModelChoice(choice("gpt-5.4", ["gpt-5.4"]), for: .codex)
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)

    runtime.hubRegistry.commitModelCache(
      kind: .agy, choice: choice("gemini-3-pro", ["gemini-3-pro"]), origin: .acp)
    XCTAssertEqual(try value(fetch(runtime, .agy)), .alreadyAvailable)
    XCTAssertEqual(runtime.modelProbeStore.status(for: .agy), .idle)
  }

  /// アダプタの更新中は取得を起動せず、その理由を CLI ごとの失敗として残す。
  func testAdapterMutationRecordsFailureWithoutProbing() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    runtime.modelProbeStore.isAdapterMutating = { $0 == .codex }

    XCTAssertEqual(
      try value(fetch(runtime, .codex)), .failed(HarnessMessages.modelProbeAdapterMutating))
    XCTAssertEqual(
      runtime.modelProbeStore.status(for: .codex),
      .failed(HarnessMessages.modelProbeAdapterMutating))
    XCTAssertTrue(provider.calls.get().isEmpty)
  }

  /// 同じ CLI・同じカスタムコマンドの取得は 1 回の起動へ合流し、別の workspace のカスタムコマンドは別に取得する。
  func testConcurrentFetchesShareOneProbePerAdapterCommand() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gates = [AsyncGate(), AsyncGate()]
    provider.gates.set(gates)
    provider.outcomes.set([.codex: .fetched(choice: choice("a", ["a"]), origin: .acp)])

    let first = fetch(runtime, .codex)
    let joined = fetch(runtime, .codex)
    let otherWorkspace = fetch(runtime, .codex, command: .some("ws-codex-acp"))
    pumpMain(until: { gates.allSatisfy(\.hasEntered) })
    gates.forEach { $0.release() }
    _ = try [first, joined, otherWorkspace].map(value)

    // 2 つの取得は並行に起動するため、起動の順は決まらない。
    let commands = provider.calls.get().map { $0.command ?? "" }
    XCTAssertEqual(commands.sorted(), ["", "ws-codex-acp"])
  }

  /// 取得の起動から回収までは、その CLI のアダプタを使用中としてアダプタ管理の回収・削除を止める。
  func testProbingKindIsAdapterInUseUntilReclaimed() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gate = AsyncGate()
    provider.gates.set([gate])

    let task = fetch(runtime, .codex)
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(runtime.adapterManager.isKindInUse(.codex))
    XCTAssertTrue(runtime.needsDeferredShutdown)

    gate.release()
    _ = try value(task)
    XCTAssertFalse(runtime.adapterManager.isKindInUse(.codex))
  }

  /// 取得中にアダプタの構成が変わったら、その取得の結果を書き戻さず、取得前の状態へ戻す。
  func testAdapterConfigurationChangeDiscardsInFlightResult() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gate = AsyncGate()
    provider.gates.set([gate])
    provider.outcomes.set([.codex: .fetched(choice: choice("old", ["old"]), origin: .acp)])

    let task = fetch(runtime, .codex)
    pumpMain(until: { gate.hasEntered })
    runtime.invalidateAdapterConfiguration(for: .codex)
    gate.release()
    _ = try value(task)

    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)
  }

  /// `agy models` の近似の候補は近似のキャッシュを更新するが、実接続で得た正本（現在モデルあり）は上書きしない。
  /// 正本があれば `agy models` を起動せず、起動中に正本が届いた後の書き戻しも正本を残す。
  func testAgyAuthoritativeCacheIsNotReplacedByCLIModels() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let approx = choice("", ["gemini-3-pro", "gemini-3-flash"])
    provider.outcomes.set([.agy: .fetched(choice: approx, origin: .cliModels)])
    XCTAssertEqual(try value(fetch(runtime, .agy, force: true)), .fetched(approx))

    let authoritative = choice("gemini-3-pro", ["gemini-3-pro"])
    runtime.hubRegistry.commitModelCache(kind: .agy, choice: authoritative, origin: .acp)
    XCTAssertEqual(try value(fetch(runtime, .agy, force: true)), .preservedAuthoritative)
    XCTAssertEqual(provider.calls.get().count, 1, "正本があれば agy models を起動しない")
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(kind: .agy, choice: approx, origin: .cliModels),
      .preservedAuthoritative)
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .agy), authoritative)
  }
}
