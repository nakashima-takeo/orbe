import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessHubRegistryQuotaHintsTests {
  func testConnectedClaudeParentEmitsChangedHubIdWhenConfiguredCommandLaunchHintsChange() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let cmdA = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --tag a"
    let cmdB = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --tag b"
    var configured = cmdA
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = configured
      return EffectiveSettings(layer)
    }
    let adapterA = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "claude", "--add-model", "default",
        "--default-model-description", "Sonnet 4.6",
      ],
      customAdapterCommand: cmdA)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(workspaceId: workspace, kind: .claude, launcher: { _ in adapterA }))
    }

    configured = cmdB
    runtime.invalidateAdapterConfiguration(
      for: .claude, scope: .workspace(workspace, affectsFront: true, commands: .matching(cmdA)))
    let sourceB = runtime.probeSource(for: .claude, workspaceId: workspace)
    XCTAssertEqual(
      registry.displayQuotaModelHints(for: sourceB, hub: hub).claudeDefaultDescription,
      "Sonnet 4.6")
    XCTAssertEqual(registry.launchModelHints(for: sourceB, hub: hub), .empty)

    var observedTargets: [Set<ObjectIdentifier>] = []
    registry.onQuotaModelHintsChanged = { kind, ids in
      if kind == .claude { observedTargets.append(ids) }
    }
    let opus = claudeDefaultChoice("Opus 4.6")
    XCTAssertEqual(
      registry.commitModelCache(kind: .claude, choice: opus, origin: .acp, source: sourceB), .saved)
    XCTAssertEqual(
      registry.displayQuotaModelHints(for: sourceB, hub: hub).claudeDefaultDescription,
      "Sonnet 4.6")
    XCTAssertEqual(
      registry.launchModelHints(for: sourceB, hub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(observedTargets, [[ObjectIdentifier(hub)]])
  }

  func testLaunchAndDisplayQuotaModelHintsAgreeForDisconnectedOrEmptyOptionsClaudeParent() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let script = try makeHintACPAdapterScript()
    func openHintHub(_ arg: String) throws -> HarnessHub {
      try Support.awaitMain {
        try await registry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .claude,
            launcher: { _ in
              HarnessAdapterCommand(executable: "/usr/bin/python3", arguments: [script, arg])
            }))
      }
    }
    let disconnectedHub = try openHintHub("Sonnet 4.6")
    let emptyHub = try openHintHub("empty")
    let otherHub = try openHintHub("Opus 4.6")
    Support.awaitMainVoid { await disconnectedHub.rootSession.releaseConnection(exited: false) }
    let source = runtime.probeSource(for: .claude, workspaceId: workspace)
    let opusHint = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")

    func assertFallbackAgreement() {
      for hub in [disconnectedHub, emptyHub] {
        XCTAssertNil(hub.verifiedModelChoice(for: .claude, validFor: source))
        XCTAssertEqual(
          HarnessModelCatalog.resolveOptions(
            for: .claude, hubRegistry: registry, currentHub: hub, source: source),
          .empty)
        XCTAssertEqual(registry.launchModelHints(for: source, hub: hub), opusHint)
        XCTAssertEqual(registry.displayQuotaModelHints(for: source, hub: hub), opusHint)
      }
    }
    assertFallbackAgreement()

    if let task = registry.beginShutdown(hub: otherHub) {
      Support.awaitMainVoid { await task.value }
    }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Opus 4.6"), origin: .acp, source: source),
      .saved)
    assertFallbackAgreement()
  }
}
