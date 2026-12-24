import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// CLI の検出から始まるアダプタの自動導入と、導入中のタブの動き——待っているあいだも普段どおり選んで送れること、
/// 送った文が導入の完了で届くこと、導入の失敗と停止で送った文を失わないこと——を守る。
///
/// 壊れると何が起きるか: CLI を入れただけの利用者が、設定画面を開いて導入するまで始められない。導入中に送った文が
/// 失敗のバナーで返る、または消える。使いたい CLI の導入が始まっても、先に使えた CLI で会話が始まる。
extension WindowControllerHarnessAdapterTests {
  /// 起動直後に `agy` が選ばれていたドラフトのタブは、CLI の検出で始まった codex の導入とともに codex へ替わり、
  /// 導入中に送った文は、接続中のまま待って導入の完了後に届く。
  func testMessageSentDuringAutoInstallIsDeliveredWhenInstallCompletes() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex, .agy], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    XCTAssertEqual(body.draftConfig?.kind, .agy, "前提: 検出の前は、使える agy が初期選択になる")
    stream.composer.updateDraftFromUser("!say sent-while-installing")

    pumpMain(until: { gate.hasEntered }, "CLI の検出だけで codex の導入が始まる")
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    XCTAssertEqual(stream.composer.draft, "!say sent-while-installing", "選び直しても書きかけの文を保つ")
    XCTAssertNil(stream.draftPresentation?.selectedAdapterProblem, "導入中は未導入の案内を出さない")

    submitAndWaitForInstall(stream, in: wc)
    XCTAssertTrue(body.isConnecting)
    gate.release()
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "導入の完了で接続して送る")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("sent-while-installing"))
  }

  /// CLI の検出より前に送って失敗した前面のタブは、導入が始まると、送った文を保ったまま優先順の先頭の CLI で接続し直す。
  func testMessageSentBeforeDetectionIsResentWithPreferredCLI() throws {
    let wc = try openWithDetectedCLIs(
      [.claude, .codex],
      transport: AdapterSupport.makeRegistryTransport([
        .claude: fakeACPDistribution(.claude), .codex: fakeACPDistribution(.codex),
      ]))
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .codex, model: "fake-large"),
        HarnessFallbackCandidate(kind: .claude, model: "fake-large"),
      ], scope: .global)
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say sent-too-early"))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    XCTAssertNotNil(body.connectFailure, "前提: 検出の前はどの CLI も使えず失敗する")

    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "自動導入で接続し直して送る")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertEqual(hub.rootSession.kind, .codex, "同時に導入が始まっても優先順に従う")
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("sent-too-early"))
  }

  /// 待っていた導入が失敗すると、ほかに使える CLI があっても切り替えずに未導入の失敗を示し、送った文を入力欄へ戻す。
  /// 送信を始めた CLI の選択は、後からほかの CLI が使えるようになっても変わらない。
  func testInstallFailureReportsMissingAdapterAndKeepsMessageAndSelection() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex, .agy],
      transport: makeCodexFakeACPTransport(downloadGate: gate, shouldFailDownload: true))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say undelivered")
    submitAndWaitForInstall(stream, in: wc)

    gate.release()
    pumpMain(until: { !body.isConnecting }, "導入の失敗で待機が終わる")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertEqual(stream.composer.draft, "!say undelivered")

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    XCTAssertEqual(body.draftConfig?.kind, .codex, "送信を始めた選択は変えない")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
  }

  /// 導入を待つあいだに停止すると、送信だけを取り消して文を入力欄へ戻す。導入は続き、終わっても送り直さない。
  func testStopWhileWaitingForInstallCancelsOnlyTheMessage() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say stopped")
    submitAndWaitForInstall(stream, in: wc)

    stream.interruptConversation()
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(stream.composer.draft, "!say stopped")

    gate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "導入は最後まで続く")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex],
      .installed(HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: false))
    XCTAssertFalse(body.isConnecting)
    XCTAssertEqual(stream.composer.draft, "!say stopped")
  }

  /// モデルポップオーバーで導入中の CLI のモデル候補の取得を始めると、取得中のまま待ち、導入の完了後に取得する。待つあいだに
  /// エージェントの `ListModels` が同じ CLI の取得を拒否されても、取得中の表示を保つ。
  func testModelFetchFromPopoverWaitsForInstall() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5.4",
      options: [HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4")])
    provider.outcomes.set([.codex: .fetched(choice: choice, origin: .acp)])
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (_, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")

    stream.openModelPalette()
    try XCTUnwrap(wc.model.harnessModelPalette).fetchModels(for: .codex, force: false)
    let store = wc.harnessRuntime.modelProbeStore
    pumpMain(until: { store.status(for: .codex) == .fetching }, "取得中のまま待つ")
    let report = try Support.awaitMain {
      try await wc.harnessRuntime.listModels(
        HarnessListModelsInput(cli: .codex, refresh: false), workspaceId: wc.current.id,
        currentHub: nil)
    }
    XCTAssertTrue(
      report.contains(HarnessMessages.modelProbeAdapterMutating), "前提: ListModels は待たずに拒否される")
    XCTAssertEqual(store.status(for: .codex), .fetching)
    XCTAssertTrue(provider.calls.get().isEmpty, "導入中のアダプタは起動しない")

    gate.release()
    pumpMain(
      until: { wc.harnessHubRegistry.cachedModelChoice(for: .codex) == choice }, "導入の完了後に取得する")
    pumpMain(until: { store.status(for: .codex) == .idle }, "取得が終わる")
  }

  // MARK: - Helpers

  /// 検出できる CLI を PATH に置き、自動導入を有効にして開く。起動時の検出は、メインキューが回るまで終わらない。
  private func openWithDetectedCLIs(
    _ kinds: [HarnessAgentKind], transport: StubHarnessAdapterHTTPTransport
  ) throws -> WindowController {
    let bin = TestScratch.caseDir.appendingPathComponent("cli-bin", isDirectory: true)
    for kind in kinds { try AdapterSupport.makeExecutable(in: bin, name: kind.rawValue) }
    AdapterSupport.useShellPath("\(bin.path):/usr/bin:/bin")
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    wc.harnessRuntime.installsAdaptersAutomatically = true
    return wc
  }

  private func launchDraft(in wc: WindowController) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    return (body, try XCTUnwrap(body.hostView.streamModel))
  }

  /// 入力欄の文を送り、codex の起動コマンドの解決が導入の完了を待ち始めるまで進める。
  private func submitAndWaitForInstall(_ stream: HarnessStreamModel, in wc: WindowController) {
    stream.submitComposer()
    pumpMain(
      until: {
        guard case .starting(let hub)? = wc.harnessHubRegistry.entries.values.first else {
          return false
        }
        return hub.rootSession.process == .connecting
      }, "起動コマンドの解決を始める")
    nextTurn()
  }
}
