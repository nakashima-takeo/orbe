import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgyProbeTests {
  private func resolveConversationAndProbes(
    _ resolver: HarnessAdapterResolver, custom: String?, path: String
  ) throws -> [HarnessAdapterCommand] {
    let launched = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
    let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: launched))
    guard case .command(let models) = resolver.resolveAgyModels(customCommand: custom, path: path)
    else { throw HarnessAdapterError.adapterNotInstalled(.agy) }
    return [launched, usage.command, models]
  }

  func testResolvedExecutablesIgnorePATHAndOnlyManagedOnesDisableTheSelfUpdate() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let adapters = root.appendingPathComponent("adapters")
    for name in ["agy", "node"] {
      try HarnessAdapterTestSupport.makeExecutable(in: bin, name: name)
    }
    let resolver = HarnessAdapterResolver(adaptersFolder: { adapters }, baseEnvironment: [:])
    func check(custom: String? = nil, isManaged: Bool = false, line: UInt = #line) throws {
      let commands = try ["/a", "/b"].map {
        try resolveConversationAndProbes(resolver, custom: custom, path: "\(bin.path):\($0)")
      }
      for (earlier, later) in zip(commands[0], commands[1]) {
        XCTAssertNotEqual(earlier, later, line: line)
        XCTAssertTrue(earlier.hasSameTarget(as: later), line: line)
        XCTAssertEqual(
          earlier.environment?["AGY_CLI_DISABLE_AUTO_UPDATE"], isManaged ? "true" : nil, line: line)
      }
    }

    try check(custom: "agy acp")
    try check()
    let env = ["AGY_CLI_DISABLE_AUTO_UPDATE": "false"]
    try HarnessAdapterTestSupport.seedManagedBinary(
      in: adapters, seed: .init(kind: .agy, args: ["acp"], env: env))
    try check(isManaged: true)
    try check(custom: "agy acp")
    for runtime in [HarnessNPXRuntime.node, .direct] {
      try HarnessAdapterTestSupport.seedManagedNPX(
        in: adapters,
        seed: .init(kind: .agy, runtime: runtime, args: ["acp"], env: env, mode: 0o755))
      try check(isManaged: true)
    }
  }

  @MainActor
  func testConfirmedQuotaIsUsedWhenPATHResolvesToTheSameExecutable() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let limit = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    let commands: [String?] = [nil, "agy acp"]
    for custom in commands {
      let path = LockedBox("\(bin.path):/a")
      let provider = StubHarnessUsageProvider()
      provider.outcomes.set([.agy: .loaded(pools: [limit], overage: nil)])
      provider.agyAdapters.set([
        custom: try resolver.resolveCommand(for: .agy, customCommand: custom, path: path.get())
      ])
      let store = HarnessUsageStore(provider: provider)
      store.agyAdapterCommandProvider = {
        try? resolver.resolveCommand(for: .agy, customCommand: $0, path: path.get())
      }
      let refresh = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: custom])
      HarnessEngineTestSupport.awaitMainVoid { await refresh.value }
      XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools, [limit])

      path.set("\(bin.path):/b")
      XCTAssertEqual(
        store.launchQuotas(agyCommand: custom)[.agy]?.pools, [limit])
    }
  }

  @MainActor
  func testCustomSearchPinsTheConversationModelsAndWarningToTheOriginalExecutable() throws {
    let root = TestScratch.caseDir.appendingPathComponent("work 'dir")
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    let log = root.appendingPathComponent("calls")
    let path = "\(first.path):\(second.path)"
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path])
    let custom = "agy acp"
    let connected = try HarnessAdapterTestSupport.makeExecutable(
      in: second, name: "agy", body: Self.script)
    let adapter = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
    let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
    let provider = HarnessStandaloneUsageProvider(
      adapterResolver: resolver, pathProvider: { path }, timeout: 10)
    let store = HarnessUsageStore(provider: provider)
    store.agyAdapterCommandProvider = {
      try? resolver.resolveCommand(for: .agy, customCommand: $0, path: path)
    }
    let workspace = UUID()
    func verify() throws -> HarnessAgyExhaustionVerification {
      try HarnessEngineTestSupport.awaitMain {
        await store.verifyAgyQuotaExhaustion(forModel: nil, workspaceId: workspace, usage: usage)
      }
    }
    let preferred = try HarnessAdapterTestSupport.makeExecutable(
      in: first, name: "agy", body: Self.script)
    let current = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
    XCTAssertFalse(current.hasSameTarget(as: adapter))
    try run(adapter)
    try run(try XCTUnwrap(adapter.agySubcommand(["models"])))
    try run(try XCTUnwrap(current.agySubcommand(["models"])))
    let refresh = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: custom])
    HarnessEngineTestSupport.awaitMainVoid { await refresh.value }
    XCTAssertEqual(try verify(), .notExhausted)
    XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools.map(\.id), ["first"])
    try FileManager.default.removeItem(at: connected)
    XCTAssertEqual(try verify(), .inconclusive)
    XCTAssertEqual(store.launchQuotas(agyCommand: custom)[.agy]?.pools.map(\.id), ["first"])
    XCTAssertEqual(
      try String(contentsOf: log, encoding: .utf8),
      "second acp\nsecond models\nfirst models\nfirst usage --json\nsecond usage --json\n")
    try FileManager.default.removeItem(at: preferred)
    guard
      case .unsupportedCustomCommand = resolver.resolveAgyModels(customCommand: custom, path: path)
    else {
      return XCTFail(custom)
    }
    XCTAssertNil(store.launchQuotas(agyCommand: custom)[.agy])
  }

  func testSymlinkLaunchNameSelectsTheSameConversationModelsAndUsage() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("shims 'dir")
    let log = root.appendingPathComponent("calls")
    let target = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "dispatcher",
      body: #"""
        #!/bin/sh
        [ "${0##*/}" = agy ] || exit 2
        printf '%s %s\n' "$0" "$*" >> "$PROBE_LOG"
        """#)
    let link = bin.appendingPathComponent("agy")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path])
    let commands = try resolveConversationAndProbes(resolver, custom: "agy acp", path: bin.path)
    for command in commands { try run(command) }
    XCTAssertEqual(
      try String(contentsOf: log, encoding: .utf8),
      "\(link.path) acp\n\(link.path) usage --json\n\(link.path) models\n")
  }

  @MainActor
  func testSymlinkRetargetingInvalidatesModelsQuotaAndWarningVerification() throws {
    let root = TestScratch.caseDir
    let log = root.appendingPathComponent("calls")
    let link = root.appendingPathComponent("agy")
    let first = try HarnessAdapterTestSupport.makeExecutable(in: root, name: "a", body: Self.script)
    let second = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "b", body: Self.script)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path, "HOME": root.path])
    let provider = HarnessStandaloneUsageProvider(
      adapterResolver: resolver, pathProvider: { root.path }, timeout: 10)
    let modelProvider = HarnessStandaloneModelProbeProvider(
      adapterResolver: resolver, pathProvider: { root.path }, timeout: 10)
    let commands: [String?] = [
      nil, "agy acp", "'\(link.path)' acp", "~/agy acp", #""$HOME/agy" acp"#,
    ]
    for custom in commands {
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
      let store = HarnessUsageStore(provider: provider)
      store.agyAdapterCommandProvider = {
        try? resolver.resolveCommand(for: .agy, customCommand: $0, path: root.path)
      }
      let original = try resolveConversationAndProbes(resolver, custom: custom, path: root.path)
      let originalSource = HarnessProbeSource(
        kind: .agy, customAdapterCommand: custom, agyModels: .command(original[2]))
      let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: original[0]))
      func verify() throws -> HarnessAgyExhaustionVerification {
        try HarnessEngineTestSupport.awaitMain {
          await store.verifyAgyQuotaExhaustion(forModel: nil, workspaceId: UUID(), usage: usage)
        }
      }
      XCTAssertEqual(try verify(), .notExhausted)
      XCTAssertNotNil(store.launchQuotas(agyCommand: custom)[.agy])
      try Data().write(to: log)
      try FileManager.default.removeItem(at: link)
      XCTAssertEqual(try verify(), .inconclusive)
      XCTAssertEqual(
        try HarnessTestSupport.awaitResult {
          await modelProvider.fetchModels(from: originalSource)
        },
        .failed(HarnessMessages.modelProbeExited))
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
      let changed = try resolveConversationAndProbes(resolver, custom: custom, path: root.path)
      for (before, after) in zip(original, changed) {
        XCTAssertFalse(before.hasSameTarget(as: after))
      }
      XCTAssertNil(store.launchQuotas(agyCommand: custom)[.agy])
      XCTAssertEqual(try verify(), .inconclusive)
      XCTAssertEqual(
        try HarnessTestSupport.awaitResult {
          await modelProvider.fetchModels(from: originalSource)
        },
        .failed(HarnessMessages.modelProbeExited))
      XCTAssertEqual(try Data(contentsOf: log), Data())
      try FileManager.default.removeItem(at: link)
    }
  }

  private func run(_ command: HarnessAdapterCommand) throws {
    _ = try HarnessTestSupport.awaitResult {
      await HarnessAgyCommand.run(command: command, timeout: 10, stoppers: .init())
    }
  }

  func testCustomSearchUsesThePathOfTheConversationEnvironment() throws {
    let bundled = try XCTUnwrap(BundledResources.root).appendingPathComponent("bin")
    let log = TestScratch.caseDir.appendingPathComponent("calls")
    try HarnessAdapterTestSupport.makeExecutable(in: bundled, name: "custom-agy", body: Self.script)
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path])
    let custom = "custom-agy acp"
    let commands = try resolveConversationAndProbes(resolver, custom: custom, path: "/usr/bin")
    for command in commands { try run(command) }
    XCTAssertEqual(
      try String(contentsOf: log, encoding: .utf8), "bin acp\nbin usage --json\nbin models\n")
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = custom
    XCTAssertTrue(
      resolver.inspect(
        for: .agy, settings: EffectiveSettings(settings), installingKinds: [], path: "/usr/bin"
      ).answersModelProbe)
  }

  func testPathAssignmentsSelectTheExecutableBeforeLaunch() throws {
    let root = TestScratch.caseDir
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    let log = root.appendingPathComponent("calls")
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path])
    for directory in [first, second] {
      try HarnessAdapterTestSupport.makeExecutable(in: directory, name: "agy", body: Self.script)
    }
    for prefix in [
      "PATH='\(second.path)':$PATH", "env PATH=\"\(second.path):$PATH\"",
      "PATH='\(first.path)' /usr/bin/env PATH='\(second.path)'",
    ] {
      try Data().write(to: log)
      let commands = try resolveConversationAndProbes(
        resolver, custom: "\(prefix) agy acp", path: "\(first.path):/usr/bin")
      for command in commands { try run(command) }
      XCTAssertEqual(
        try String(contentsOf: log, encoding: .utf8),
        "second acp\nsecond usage --json\nsecond models\n")
    }
  }
}

extension HarnessAgyProbeTests {
  func testSystemExecutableBehindSymlinkIsExcludedForEverySpelling() throws {
    let home = TestScratch.caseDir
    let link = home.appendingPathComponent("agy")
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: "/usr/bin/open")
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": home.path])
    for word in ["agy", ShellWord.quoted(link.path), "~/agy", #""$HOME/agy""#] {
      let custom = word + " acp"
      let launch = try resolver.resolveCommand(for: .agy, customCommand: custom, path: home.path)
      XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: launch), custom)
      guard case .unsupportedCustomCommand = launch.agyModels else { return XCTFail(custom) }
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = custom
      XCTAssertFalse(
        resolver.inspect(
          for: .agy, settings: EffectiveSettings(layer),
          installingKinds: [], path: home.path
        ).answersModelProbe, custom)
    }
  }

  func testEnvKeepsCommandNameWhenSearchPathContainsEquals() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("profile=A")
    let log = TestScratch.caseDir.appendingPathComponent("calls")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy", body: Self.script)
    let path = "\(bin.path):/usr/bin"
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["PROBE_LOG": log.path])
    let custom = "env PROFILE=A agy acp"
    let launch = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: launch))
    guard case .unsupportedCustomCommand = launch.agyModels else { return XCTFail(custom) }
    try run(launch)
    for command in try resolveConversationAndProbes(resolver, custom: "agy acp", path: path) {
      try run(command)
    }
    XCTAssertEqual(
      try String(contentsOf: log, encoding: .utf8),
      "A acp\nprofile=A acp\nprofile=A usage --json\nprofile=A models\n")
  }

  func testEnvironmentLauncherVerifiesRealPathAndRejectsFakeEnvOrEnvOptions() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let fakeDir = root.appendingPathComponent("fake")
    let shimDir = root.appendingPathComponent("shim")
    let agy = try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy", body: Self.script)
    _ = try HarnessAdapterTestSupport.makeExecutable(in: fakeDir, name: "env")
    try FileManager.default.createDirectory(at: shimDir, withIntermediateDirectories: true)
    let envLink = shimDir.appendingPathComponent("env")
    try FileManager.default.createSymbolicLink(
      atPath: envLink.path, withDestinationPath: "/usr/bin/env")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })

    let fakeLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: "env PROFILE=A agy acp",
      path: "\(fakeDir.path):\(bin.path):/usr/bin"
    )
    XCTAssertNil(fakeLaunch.agyLaunch?.executable)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: fakeLaunch))
    XCTAssertFalse(
      supportsProbe(
        "env PROFILE=A agy acp", path: "\(fakeDir.path):\(bin.path):/usr/bin", resolver: resolver))

    let shimPath = "\(shimDir.path):\(bin.path)"
    let shimLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: "env PROFILE=A agy acp", path: shimPath)
    let shimUsage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: shimLaunch))
    XCTAssertEqual(
      shimUsage.command.arguments,
      [
        "-c", "--", "/usr/bin/env PROFILE=A \(ShellWord.quoted(agy.path)) \"$@\"", "_", "usage",
        "--json",
      ])

    let missingEnv = "/var/../usr/bin/env agy acp"
    XCTAssertFalse(supportsProbe(missingEnv, path: "\(bin.path):/usr/bin", resolver: resolver))
    let missingLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: missingEnv, path: "\(bin.path):/usr/bin")
    XCTAssertNil(missingLaunch.agyLaunch?.executable)

    let splitLink = root.appendingPathComponent("deep/link")
    try FileManager.default.createDirectory(
      at: splitLink.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: splitLink.path, withDestinationPath: fakeDir.path)
    let traversal = "\(splitLink.path)/../fake/env PROFILE=A agy acp"
    let traversalLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: traversal, path: "\(bin.path):/usr/bin")
    XCTAssertNil(traversalLaunch.agyLaunch?.executable)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: traversalLaunch))

    let envOption = "env -S\"PROFILE=A /bin/sh\" \(ShellWord.quoted(agy.path)) acp"
    let optionLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: envOption, path: "\(bin.path):/usr/bin")
    XCTAssertNil(optionLaunch.agyLaunch?.executable)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: optionLaunch))
  }

  func testRelativePathSearchHandlesColonInCwdAndRejectsRelativeSegmentInExpandedPATH() throws {
    let root = TestScratch.caseDir
    let cwdWithColon = root.appendingPathComponent("a:b")
    let relBin = cwdWithColon.appendingPathComponent("bin")
    let target = try HarnessAdapterTestSupport.makeExecutable(in: relBin, name: "agy")
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let launch = try resolver.resolveCommand(
      for: .agy, customCommand: "PATH=./bin agy acp", path: "/usr/bin")
    let scoped = launch.inDirectory(cwdWithColon.path)
    XCTAssertEqual(scoped.agyLaunch?.executable?.launchPath, "\(cwdWithColon.path)/./bin/agy")
    XCTAssertEqual(
      scoped.agyLaunch?.executable?.realPath,
      HarnessAdapterPathValidator.canonicalRealPathWithErrno(target.path).path)

    let absDir = root.appendingPathComponent("abs")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: absDir, name: "agy")
    let relativeEnvPath = "\(absDir.path):relative"
    let expanded = try resolver.resolveCommand(
      for: .agy, customCommand: "PATH=\(ShellWord.quoted(absDir.path)):$PATH agy acp",
      path: relativeEnvPath)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: expanded))
    XCTAssertFalse(
      supportsProbe(
        "PATH=\(ShellWord.quoted(absDir.path)):$PATH agy acp", path: relativeEnvPath,
        resolver: resolver))
  }
}
