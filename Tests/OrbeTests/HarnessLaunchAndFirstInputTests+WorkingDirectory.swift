import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testDraftSelectionAndRecoveryUseEachTabsHomeDirectory() throws {
    for launcher in ["", "env "] {
      for relative in [true, false] {
        try checkDraftQuotas(launcher: launcher, relative: relative)
      }
    }
  }

  private func makeProfileWindow(
    root: URL, sub: URL, launcher: String, relative: Bool
  ) throws -> (WindowController, String) {
    for directory in [root, sub] {
      let profile = directory.appendingPathComponent("profile")
      try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
      try? FileManager.default.removeItem(at: profile.appendingPathComponent("sent"))
    }
    let wrapper = try HarnessAdapterTestSupport.makeExecutable(
      in: TestScratch.caseDir, name: "my-wrapper-\(UUID())",
      body: """
        #!/bin/sh
        [ "$1" = acp ] || exit 2
        printf '%s' "${PWD##*/}" > "$HOME/sent"
        exec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro
        """)
    let home = relative ? "./profile" : root.appendingPathComponent("profile").path
    let command = "\(launcher)HOME=\(ShellWord.quoted(home)) \(ShellWord.quoted(wrapper.path)) acp"
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = command
    settings[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let usageProvider = StubHarnessUsageProvider()
    usageProvider.outcomes.set([.agy: .notQueried])
    HarnessUsageProviderFactory.makeOverride = { usageProvider }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: settings)
    return (wc, command)
  }

  private func checkDraftQuotas(launcher: String, relative: Bool) throws {
    let root = URL(fileURLWithPath: repo.root)
    let sub = root.appendingPathComponent("sub")
    let (wc, command) = try makeProfileWindow(
      root: root, sub: sub, launcher: launcher, relative: relative)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let usage = wc.harnessRuntime.usageStore
    pumpMain(until: { usage.canRefreshManually })
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    usage.now = { now }
    try wc.harnessConfigStore.setGlobalFallbackPriority([
      Support.fake(.agy, "gemini-pro"), Support.fake(.codex),
    ])
    let adapter = try wc.harnessRuntime.adapterResolver.resolveCommand(
      for: .agy, customCommand: command, path: wc.harnessRuntime.adapterResolver.pathProvider())
    func limit(_ directory: URL, until reset: Date) {
      usage.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: nil, resetsAt: reset, rateLimit: nil, source: .acpError),
          agyAdapterCommand: adapter.inDirectory(directory.path)))
    }
    func open(_ directory: URL) throws -> WorkspaceTab {
      let opened = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: directory.path))
      return try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    }
    limit(root, until: now + 120)
    let first = try open(root)
    let second = try open(sub)
    for (tab, exhausted) in [(first, true), (second, !relative)] {
      let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
      let displayed = stream.usageTarget.quotas[.agy]?.exhaustionSummary(
        forModel: "gemini-pro", hints: .empty, at: now)
      XCTAssertEqual(displayed?.isExhausted ?? false, exhausted)
    }
    XCTAssertEqual(first.harnessBody?.draftConfig?.kind, .codex)
    XCTAssertEqual(second.harnessBody?.draftConfig?.kind, relative ? .agy : .codex)
    wc.session.reconcileHarnessTabsAfterChange(.adapterAvailabilityChanged([.claude]))
    for tab in [first, second] {
      XCTAssertTrue(wc.session.submitFreshFirstInput(.composer("!say 確認"), for: tab))
      pumpMain(until: {
        guard case .live(let hub) = tab.harnessBody?.binding else { return false }
        return Support.outcomeCount(in: hub) == 1
      })
      guard case .live(let hub) = tab.harnessBody?.binding else { return XCTFail("送信先が未確定") }
      XCTAssertEqual(
        hub.sessionSnapshot(id: "s1")?.kind, relative && tab === second ? .agy : .codex)
    }
    if relative {
      XCTAssertEqual(
        try String(contentsOf: sub.appendingPathComponent("profile/sent"), encoding: .utf8),
        sub.lastPathComponent)
      limit(sub, until: now + 240)
      try wc.harnessConfigStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      try checkRecoveryTimes(in: wc, tabs: [open(root), open(sub)], now: now)
    }
  }

  private func checkRecoveryTimes(in wc: WindowController, tabs: [WorkspaceTab], now: Date) throws {
    for tab in tabs {
      tab.harnessBody?.updateFreshDraft { $0.select(kind: .agy, model: "gemini-pro") }
      XCTAssertFalse(wc.session.submitFreshFirstInput(.composer("!say 待機"), for: tab))
    }
    wc.session.refreshFallbackUnavailableHarnessTabs()
    for (tab, reset) in zip(tabs, [now + 120, now + 240]) {
      guard
        case .allFallbackCandidatesUnavailable(let recoveryAt, _) = tab.harnessBody?
          .connectFailure
      else { return XCTFail("回復時刻が未設定") }
      XCTAssertEqual(recoveryAt, reset)
    }
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testManualNewAgyConversationRetriesOnlyTheSelectedUndatedPool() throws {
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro --add-model claude-sonnet-4"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = command
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority([
      Support.fake(.agy, "gemini-pro"), Support.fake(.codex),
    ])
    let runtime = wc.harnessRuntime
    let settings = runtime.effectiveSettingsForWorkspace(wc.current.id)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(repo.root)
    for pool in ["gemini", "3p"] {
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: nil, sessionModelHints: nil,
          detail: .init(
            poolId: pool, meterId: nil, resetsAt: nil, rateLimit: nil, source: .acpError),
          agyAdapterCommand: adapter))
    }
    let (body, stream) = try launchDraft(in: wc)
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    stream.actions.onSetDraftModel("claude-sonnet-4", .agy)
    stream.composer.updateDraftFromUser("!say 明示選択")
    stream.submitComposer()
    pumpMain(until: {
      guard case .live(let hub) = body.binding else { return false }
      return Support.outcomeCount(in: hub) == 1
    })
    guard case .live(let hub) = body.binding else { return XCTFail("明示選択での新規起動") }
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "claude-sonnet-4")
    let policy = runtime.fallbackPolicyContext(
      settings: settings, adapterStatuses: runtime.inspectAdapters(settings: settings),
      cwd: repo.root)
    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: "gemini-pro", policy: policy)
        .isLaunchable)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: "claude-sonnet-4", policy: policy)
        .isLaunchable)
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testRestoredAgySelectionDoesNotRequestRetryButConfirmingTheCurrentDraftDoes() throws {
    for confirm in [true, false] {
      var global = SettingsLayer()
      global[SettingKeys.harnessAdapterCommandAgy] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro"
      global[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
      let wc = try restoreWorkspaces(
        [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.session.finalizeHarnessForTermination()
      }
      let runtime = wc.harnessRuntime
      let settings = runtime.effectiveSettingsForWorkspace(wc.current.id)
      let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
        .inDirectory(repo.root)
      try runtime.configStore.setGlobalFallbackPriority([
        Support.fake(.agy, "gemini-pro"), Support.fake(.codex),
      ])
      if !confirm { try runtime.configStore.recordManualSelection(kind: .agy, model: "gemini-pro") }
      func limit() {
        runtime.usageStore.handleSignal(
          .quotaExceeded(
            kind: .agy, model: "gemini-pro", sessionModelHints: nil,
            detail: .init(
              poolId: "gemini", meterId: nil, resetsAt: nil, rateLimit: nil, source: .acpError),
            agyAdapterCommand: adapter))
      }
      if !confirm { limit() }
      let (body, stream) = try launchDraft(in: wc)
      if confirm {
        stream.openModelPalette()
        let palette = try XCTUnwrap(wc.model.harnessModelPalette)
        limit()
        palette.tap("agy/current")
      }
      stream.composer.updateDraftFromUser("!say 送信先")
      stream.submitComposer()
      pumpMain(
        until: {
          guard case .live(let hub) = body.binding else { return false }
          return Support.outcomeCount(in: hub) == 1
        }, "下書きの送信完了")
      guard case .live(let hub) = body.binding else { return XCTFail("初回送信に失敗") }
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, confirm ? .agy : .codex)
    }
  }

  private struct RelativeAgyWorkspaces {
    let wc: WindowController
    let dirA: URL
    let dirB: URL
  }

  private func makeRelativeAgyWorkspaces() throws -> RelativeAgyWorkspaces {
    let dirA = TestScratch.caseDir.appendingPathComponent("cwd-sel-a", isDirectory: true)
    let dirB = TestScratch.caseDir.appendingPathComponent("cwd-sel-b", isDirectory: true)
    let script =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro \"$@\"\n"
    for dir in [dirA, dirB] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      _ = try HarnessAdapterTestSupport.makeExecutable(
        in: dir.appendingPathComponent("bin"), name: "agy", body: script)
    }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = "./bin/agy acp"
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "a", rootPath: dirA.path, activeTab: 0, tabs: []),
        WorkspaceState(name: "b", rootPath: dirB.path, activeTab: 0, tabs: []),
      ], global: global)
    try wc.harnessConfigStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    return RelativeAgyWorkspaces(wc: wc, dirA: dirA, dirB: dirB)
  }

  func testUsageSelectionRefreshDoesNotTriggerManualUsagePolicyChangeForOtherDirectoryHub() throws {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .notQueried])
    HarnessUsageProviderFactory.makeOverride = { provider }
    let env = try makeRelativeAgyWorkspaces()
    let (wc, dirA, dirB) = (env.wc, env.dirA, env.dirB)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let store = wc.harnessRuntime.usageStore
    let tabA = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: dirA.path)?.tab)
    let targetA = HarnessUsageTarget.fromStream(
      try XCTUnwrap(wc.harnessHost(of: tabA)?.streamModel))
    pumpMain(until: { !store.isAnyRefreshing })
    let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
    var currentNow = baseDate
    store.now = { currentNow }
    let baseAdapter = try XCTUnwrap(store.agyAdapterCommandProvider("./bin/agy acp"))
    provider.agyAdapters.set(["./bin/agy acp": baseAdapter])

    func openWaiting(_ workspace: Workspace, _ dir: URL, _ text: String) throws -> HarnessHub {
      let hub = try Support.awaitMain {
        try await wc.harnessHubRegistry.openNew(
          Support.makeOptions(
            cwd: dir.path, workspaceId: workspace.id, kind: .agy, model: "gemini-pro",
            launcher: wc.session.makeHarnessAdapterLauncher(for: workspace)))
      }
      store.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: nil, resetsAt: baseDate + 600, rateLimit: nil,
            source: .acpError),
          agyAdapterCommand: baseAdapter.inDirectory(dir.path)))
      hub.submitHuman(text)
      return hub
    }
    let hubA = try openWaiting(wc.workspaces[0], dirA, "!say A待機")
    let hubB = try openWaiting(wc.workspaces[1], dirB, "!say B待機")
    pumpMain(until: {
      HarnessAutoFallbackProbe.isWaitingRecovery(hubA)
        && HarnessAutoFallbackProbe.isWaitingRecovery(hubB)
    })
    let waitGenB = hubB.rootSession.recoveryWait?.generation

    currentNow = baseDate + 601
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    targetA.selection().refresh(in: store, kinds: [.agy], manual: true)
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(targetA.isRefreshing)
    XCTAssertFalse(targetA.canRefreshManually)
    gate.release()
    pumpMain(until: { !store.isAnyRefreshing && Support.outcomeCount(in: hubA) == 1 })
    XCTAssertNil(hubA.rootSession.recoveryWait)
    XCTAssertTrue(HarnessAutoFallbackProbe.isWaitingRecovery(hubB))
    XCTAssertEqual(hubB.rootSession.recoveryWait?.generation, waitGenB)
    XCTAssertEqual(Support.outcomeCount(in: hubB), 0)
  }
}
