import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testMessageSentDuringAutoInstallIsDeliveredWhenInstallCompletes() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex, .agy], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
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

  func testMessageSentBeforeDetectionIsResentWithPreferredCLI() throws {
    let wc = try openWithDetectedCLIs(
      [.claude, .codex],
      transport: AdapterSupport.makeRegistryTransport([
        .claude: fakeACPDistribution(.claude), .codex: fakeACPDistribution(.codex),
      ]))
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .codex, model: "fake-large"),
        HarnessFallbackCandidate(kind: .claude, model: "fake-large"),
      ])
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say sent-too-early"))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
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

  func testInstallFailureReportsMissingAdapterAndKeepsMessageAndSelection() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex, .agy],
      transport: makeCodexFakeACPTransport(downloadGate: gate, shouldFailDownload: true))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say undelivered")
    submitAndWaitForInstall(stream, in: wc)
    let tab = try XCTUnwrap(wc.activeTab)
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    wc.session.newTab()
    XCTAssertEqual(tab.agentState, "working")

    gate.release()
    pumpMain(until: { stream.isFreshFailure }, "導入の失敗が表示される")
    XCTAssertEqual(tab.agentState, "done")
    XCTAssertEqual(sound.played.map(\.event), [.done])
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertEqual(stream.composer.draft, "!say undelivered")

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    XCTAssertEqual(body.draftConfig?.kind, .codex, "送信を始めた選択は変えない")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
  }

  func testInstallFailureOfFallbackCLIIsReportedEvenIfSelectedCLIIsAvailable() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeCodexFakeACPTransport(downloadGate: gate, shouldFailDownload: true))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let config = wc.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "fake-small")
    try config.setPoolReserved(true, kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId)
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say undelivered")
    submitAndWaitForInstall(stream, in: wc)
    XCTAssertEqual(body.connectingTarget?.kind, .codex, "前提: 温存中の claude から codex へ退避する")

    gate.release()
    pumpMain(until: { !body.isConnecting }, "導入の失敗で待機が終わる")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertEqual(stream.composer.draft, "!say undelivered")
  }

  func testMessageStaysInFlightWhenInstallRestartsBeforeFailureSettles() throws {
    let gates = [AsyncGate(), AsyncGate()]
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeTransportFailingFirstDownload(gates: gates))
    defer {
      gates.forEach { $0.release() }
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gates[0].hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say sent-once")
    submitAndWaitForInstall(stream, in: wc)

    restartInstallBeforeFailureSettles(releasing: gates[0], in: wc)
    XCTAssertTrue(body.isConnecting)
    XCTAssertEqual(wc.activeTab?.agentState, "working")
    XCTAssertTrue(try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake).played.isEmpty)
    XCTAssertEqual(stream.composer.draft, "")

    gates[1].release()
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "やり直した導入の完了で接続して送る")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("sent-once"))
    XCTAssertEqual(HarnessAutoFallbackProbe.deliveredCount(hub), 1)
    XCTAssertEqual(stream.composer.draft, "")
  }

  func testResumeKeepsWaitingWhenInstallRestartsBeforeFailureSettles() throws {
    let gates = [AsyncGate(), AsyncGate()]
    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .codex)
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeTransportFailingFirstDownload(gates: gates),
      tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)])
    defer {
      gates.forEach { $0.release() }
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    pumpMain(until: { gates[0].hasEntered }, "codex の導入が始まる")
    let tab = wc.current.tabs[1]
    wc.session.select(.tab(tab))
    let body = try XCTUnwrap(tab.harnessBody)
    waitForConnectionAwaitingInstall(in: wc)

    restartInstallBeforeFailureSettles(releasing: gates[0], in: wc)
    XCTAssertTrue(body.isConnecting)
    XCTAssertNil(body.connectFailure)

    gates[1].release()
    pumpMain(
      until: { if case .live = body.binding { true } else { false } }, "やり直した導入の完了で再開する")
  }

  func testStopWhileWaitingForInstallCancelsOnlyTheMessage() throws {
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered }, "codex の導入が始まる")
    stream.composer.updateDraftFromUser("!say stopped")
    submitAndWaitForInstall(stream, in: wc)

    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let install = try XCTUnwrap(wc.harnessAdapterCoordinator.installTask(for: .codex))
    let task = try XCTUnwrap(body.resumeTask)
    stream.interruptConversation()
    XCTAssertNil(wc.activeTab?.agentState)
    XCTAssertTrue(sound.played.isEmpty)
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(stream.composer.draft, "!say stopped")

    gate.release()
    Support.awaitMainVoid { await install.value }
    Support.awaitMainVoid { await task.value }
    XCTAssertNil(wc.activeTab?.agentState)
    XCTAssertTrue(sound.played.isEmpty)
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex],
      .installed(HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: false))
    XCTAssertFalse(body.isConnecting)
    XCTAssertEqual(stream.composer.draft, "!say stopped")
  }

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
      wc.session.finalizeHarnessForTermination()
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

  private func openWithDetectedCLIs(
    _ kinds: [HarnessAgentKind], transport: StubHarnessAdapterHTTPTransport,
    tabs: [TabState] = []
  ) throws -> WindowController {
    let bin = TestScratch.caseDir.appendingPathComponent("cli-bin", isDirectory: true)
    for kind in kinds { try AdapterSupport.makeExecutable(in: bin, name: kind.rawValue) }
    AdapterSupport.useShellPath("\(bin.path):/usr/bin:/bin")
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: tabs)])
    wc.harnessRuntime.installsAdaptersAutomatically = true
    return wc
  }

  private func launchDraft(in wc: WindowController) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
    return (body, try XCTUnwrap(wc.harnessHost(of: body)?.streamModel))
  }

  private func submitAndWaitForInstall(_ stream: HarnessStreamModel, in wc: WindowController) {
    stream.submitComposer()
    waitForConnectionAwaitingInstall(in: wc)
  }

  private func waitForConnectionAwaitingInstall(
    in wc: WindowController, after failedHub: HarnessHub? = nil
  ) {
    pumpMain(
      until: {
        guard case .starting(let hub)? = wc.harnessHubRegistry.entries.values.first,
          hub !== failedHub
        else { return false }
        return hub.rootSession.process == .connecting
      }, "起動コマンドの解決を始める")
    nextTurn()
  }

  private func makeTransportFailingFirstDownload(
    gates: [AsyncGate]
  ) throws -> StubHarnessAdapterHTTPTransport {
    let downloads = LockedBox(0)
    return try AdapterSupport.makeRegistryTransport(
      [.codex: fakeACPDistribution(.codex)],
      beforeDownload: {
        let index = downloads.mutate { count in
          defer { count += 1 }
          return count
        }
        _ = await gates[index].wait()
        if index == 0 { throw HarnessAdapterError.httpError(statusCode: 500) }
      })
  }

  private func restartInstallBeforeFailureSettles(
    releasing gate: AsyncGate, in wc: WindowController
  ) {
    guard case .starting(let hub)? = wc.harnessHubRegistry.entries.values.first else {
      return XCTFail("前提: 接続が導入を待っている")
    }
    var restarted = false
    _ = hub.addObserver { [weak hub] _ in
      guard let hub, !restarted, hub.rootSession.process != .connecting else { return }
      restarted = true
      wc.harnessAdapterCoordinator.install(kind: .codex)
    }
    gate.release()
    waitForConnectionAwaitingInstall(in: wc, after: hub)
  }
}

extension WindowControllerHarnessAdapterTests {
  func testEffortEditorAcceptsInstallationButRejectsConfigurationChangesDuringInstall() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let model = "gpt-5.4"
    let choice = HarnessModelChoice(
      configId: "model", currentValue: model,
      options: [.init(value: model, name: model)])
    provider.outcomes.set([
      .codex: .fetched(
        choice: choice, origin: .acp,
        efforts: [model: .init(options: [.init(value: "high", detail: nil)], recommended: nil)])
    ])
    let gate = AsyncGate()
    let wc = try openWithDetectedCLIs(
      [.codex], transport: makeCodexFakeACPTransport(downloadGate: gate))
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (_, stream) = try launchDraft(in: wc)
    pumpMain(until: { gate.hasEntered })
    let runtime = wc.harnessRuntime
    let store = runtime.modelProbeStore
    let source = try XCTUnwrap(stream.efforts)
    let localization = LocalizationStore(language: .ja)
    let edited = HarnessDefaultEffortEditor(
      kind: .codex, model: model,
      source: source, localization: localization)
    pumpMain(until: { store.status(for: .codex) == .fetching })
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wc.current.id, affectsFront: true))
    let waiting = HarnessDefaultEffortEditor(
      kind: .codex, model: model, source: source, localization: localization)
    pumpMain(until: { store.status(for: .codex) == .fetching })
    gate.release()
    pumpMain(until: { waiting.content.rows.compactMap(\.value) == ["high"] }, "導入後の選択肢")
    XCTAssertEqual(edited.content.rows.compactMap(\.value), [])
    XCTAssertEqual(waiting.content.rows.compactMap(\.value), ["high"])
  }
}
