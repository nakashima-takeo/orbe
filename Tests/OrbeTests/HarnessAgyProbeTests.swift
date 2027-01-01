import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessAgyProbeTests: OrbeTestCase {
  private typealias Support = HarnessAdapterTestSupport

  static let script = #"""
    #!/bin/sh
    if [ -z "$PROFILE" ]; then
      dir=${0%/*}
      PROFILE=${dir##*/}
    fi
    if [ -n "$PROBE_LOG" ]; then
      printf '%s %s\n' "$PROFILE" "$*" >> "$PROBE_LOG"
    fi
    if [ "$#" = 1 ] && [ "$1" = models ]; then
      printf '%s-high\t%s (high)\n' "$PROFILE" "$PROFILE"
    elif [ "$#" = 2 ] && [ "$1" = usage ] && [ "$2" = --json ]; then
      printf '%s%s%s\n' '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"' \
        "$PROFILE" '","buckets":[{"window":"5h","remaining_fraction":0.25}]}]}}}'
    else
      exit 2
    fi
    """#

  private func fetch(
    _ resolver: HarnessAdapterResolver, path: String, custom: String? = nil
  ) throws -> (models: HarnessModelProbeOutcome, usage: HarnessUsageFetchOutcome) {
    let models = HarnessStandaloneModelProbeProvider(
      adapterResolver: resolver, pathProvider: { path }, timeout: 10)
    let usage = HarnessStandaloneUsageProvider(
      adapterResolver: resolver, pathProvider: { path }, timeout: 10)
    let source = HarnessProbeSource(
      kind: .agy, customAdapterCommand: custom,
      agyModels: resolver.resolveAgyModels(customCommand: custom, path: path))
    return try HarnessTestSupport.awaitResult {
      (
        await models.fetchModels(from: source),
        await usage.fetchStandaloneQuota(for: .agy, customAdapterCommand: custom).outcome
      )
    }
  }

  func testModelsAndUsageUseTheConversationExecutableAndEnvironment() throws {
    let home = TestScratch.caseDir
    let bin = home.appendingPathComponent("bin")
    let adapters = home.appendingPathComponent("adapters")
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adapters }, pathProvider: { home.path },
      baseEnvironment: ["HOME": home.path, "PROFILE": "path"])
    func check(
      _ profile: String, path: String, custom: String? = nil, line: UInt = #line
    ) throws {
      let result = try fetch(resolver, path: path, custom: custom)
      guard case .fetched(let choice, .cliModels, let efforts) = result.models,
        case .loaded(let pools, _) = result.usage
      else { return XCTFail("\(result)", line: line) }
      XCTAssertEqual(choice.options.map(\.value), [profile], line: line)
      XCTAssertEqual(efforts[profile]?.options.map(\.value), ["high"], line: line)
      XCTAssertEqual(pools.map(\.id), [profile], line: line)
      XCTAssertEqual(pools.first?.fiveHour?.usedPercent, 75, line: line)
    }

    try Support.makeExecutable(in: bin, name: "agy", body: Self.script)
    try check("path", path: bin.path)
    try Support.seedManagedBinary(
      in: adapters,
      seed: .init(
        kind: .agy, cmd: "antigravity", args: ["acp", "--process-per-session"],
        env: ["PROFILE": "managed"], body: Self.script))
    try check("managed", path: home.path)
    try check("managed", path: bin.path)
    try Support.makeExecutable(in: bin, name: "custom agy", body: Self.script)
    try check(
      "custom", path: home.path,
      custom: #"exec /usr/bin/env PROFILE=custom "$HOME/bin/custom agy" acp --process-per-session"#)
    try check("custom", path: bin.path, custom: #"'exec' /usr/bin/env 'PROFILE=custom' agy acp"#)
    try check("tilde", path: home.path, custom: "PROFILE=tilde ~/bin/agy 'acp'")
  }

  private func supportsProbe(_ custom: String, path: String, resolver: HarnessAdapterResolver)
    -> Bool
  {
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = custom
    return resolver.inspect(
      for: .agy, settings: EffectiveSettings(settings), installingKinds: [], path: path
    ).answersModelProbe
  }

  func testCustomPrefixPreservesShellSyntaxAndReplacesAllACPArguments() throws {
    let home = TestScratch.caseDir
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": home.path])
    let bin = home.appendingPathComponent("bin")
    let binary = try Support.makeExecutable(in: bin, name: "agy")
    let spaced = try Support.makeExecutable(
      in: home.appendingPathComponent("custom bin"), name: "agy")
    try Support.makeExecutable(in: bin, name: "my-wrapper")
    try FileManager.default.createDirectory(
      at: home.appendingPathComponent("lib"), withIntermediateDirectories: true)
    let path = "\(bin.path):/usr/bin"
    let agy = ShellWord.quoted(binary.path)
    let direct = [
      agy, ShellWord.quoted(spaced.path), "exec ~/bin/agy", "'/usr/bin/env' \(agy)",
      #"PROFILE='$1' "${HOME}/bin/agy""#, #""$HOME/bin/agy""#,
      "exec /usr/bin/env \(agy)", #""$HOME/lib/../bin/agy""#,
    ]
    let wrapper = ShellWord.quoted(bin.appendingPathComponent("my-wrapper").path)
    let empty = bin.appendingPathComponent("empty bin")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let searched = [
      "", "'exec' ", #""command" "#, "PATH=\(ShellWord.quoted(empty.path)):$PATH ",
      "exec /usr/bin/./env PROFILE=A ",
      "PROFILE='$ORBE_JOB_WORKSPACE' ", #"PROFILE="\$(setup)" "#, "PROFILE='$DIRSTACK' ",
      "PROFILE=$MY_PROFILE ", "PROFILE=$ORBE_JOB_OUTPUT_SUFFIX ", "PROFILE='{1..3}' ",
      "PATH=/bin:${PATH} ", "/USR/BIN/ENV PROFILE=A ", "PROFILE=~ ",
    ]
    let environment = [
      "'PROFILE=A'", #""PATH=/usr/bin:${PATH}""#, #"PROFILE="{a,b}""#,
      #"PROFILE=\{a,b\}"#, #"PROFILE={a\,b}"#,
    ]
    let cases =
      direct.map { ($0, $0) } + searched.map { ($0 + "agy", $0 + agy) }
      + environment.map { ("env \($0) agy", "/usr/bin/env \($0) \(agy)") }
      + [
        ("my-wrapper", wrapper), ("env KEY=value my-wrapper", "/usr/bin/env KEY=value \(wrapper)"),
        ("'env' PROFILE=A agy", "/usr/bin/env PROFILE=A \(agy)"),
        (
          #"KEY="a b" exec env PROFILE=work COLOR=1 "$HOME/bin/agy""#,
          #"KEY="a b" exec /usr/bin/env PROFILE=work COLOR=1 "$HOME/bin/agy""#
        ),
        (
          #"KEY="a b" exec env PROFILE=work COLOR=1 agy"#,
          #"KEY="a b" exec /usr/bin/env PROFILE=work COLOR=1 \#(agy)"#
        ),
      ]
    for (prefix, expected) in cases {
      let custom = "  \(prefix)  \"acp\" --process-per-session --flag=\"$VALUE\"  "
      let resolution = resolver.resolveAgyModels(customCommand: custom, path: path)
      guard case .command(let models) = resolution else { return XCTFail(custom) }
      let launched = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
      let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: launched), custom)
      for (probe, arguments) in [(models, ["models"]), (usage.command, ["usage", "--json"])] {
        XCTAssertEqual(probe.executable, "/bin/sh", custom)
        XCTAssertEqual(
          probe.arguments, ["-c", "--", expected + " \"$@\"", "_"] + arguments, custom)
      }
      XCTAssertTrue(supportsProbe(custom, path: path, resolver: resolver), custom)
    }
  }

}

extension HarnessAgyProbeTests {
  func testAssignmentExpansionAndQuotedACPPaths() throws {
    let bin = TestScratch.caseDir
    let path = "\(bin.path):/usr/bin"
    let home = "/Users/Test User"
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil }, baseEnvironment: ["HOME": home])
    try Support.makeExecutable(in: bin, name: "agy", body: Self.script)
    for prefix in ["PROFILE=$HOME/x", #"env PROFILE="$HOME/x""#, "env PROFILE=$HOME/x"] {
      for (option, valid) in [
        (#"--log-file "$HOME/Library/Logs/agy.log""#, true),
        (#"--log-file="$HOME/Library/Logs/agy.log""#, true),
        (#"--add-dir "${HOME}/work""#, true), (#"--add-dir="${HOME}/work""#, true),
        ("--log-file ~/Library/Logs/agy.log", true), ("--add-dir ~/work", true),
        ("--add-dir ~/work/$OPTION", false), ("--log-file $HOME/log", false),
        ("--add-dir ~/work/*", false), ("--gemini-dir ~/work", false),
        ("--log-file ~/log --app-data-dir ~/profile", false),
      ] {
        let accepted = valid && prefix != "env PROFILE=$HOME/x"
        let custom = "\(prefix) agy acp \(option)"
        let launched = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
        XCTAssertEqual(HarnessAgyUsageCommand(adapterCommand: launched) != nil, accepted, custom)
        XCTAssertEqual(supportsProbe(custom, path: path, resolver: resolver), accepted, custom)
        XCTAssertEqual(launched.agySubcommand(["models"]) != nil, accepted, custom)
        if accepted {
          let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: launched))
          let result = try HarnessTestSupport.awaitResult {
            await HarnessAgyCommand.run(command: usage.command, timeout: 10, stoppers: .init())
          }
          guard case .finished(let output) = result else { return XCTFail(custom) }
          let json = try XCTUnwrap(HarnessJSONValue.parse(line: output.stdout.data))
          XCTAssertEqual(
            json["command"]?["data"]?["groups"]?.arrayValue?.first?["name"], .string("\(home)/x"))
        }
      }
    }
  }

  func testOnlyStableCommandsWithACPAsFirstArgumentCanBeProbed() throws {
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let bin = TestScratch.caseDir
    for name in ["agy", "uvx", "bunx", "pnx", "pnpx"] {
      try Support.makeExecutable(in: bin, name: name)
    }
    let path = "\(bin.path):/usr/bin"
    for custom in Self.unsupportedCommands {
      let resolution = resolver.resolveAgyModels(customCommand: custom, path: path)
      guard case .unsupportedCustomCommand = resolution else { return XCTFail(custom) }
      let launched = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
      XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: launched), custom)
      XCTAssertFalse(supportsProbe(custom, path: path, resolver: resolver), custom)
    }
  }

  private static let unsupportedCommands = [
    "wrapper", "node adapter.js acp", "agy --mode acp", "agy $MODE", "agy acp | filter",
    "bunx acp", "pnx acp", "pnpx acp",
    "/opt/bin/bunx acp", "/opt/bin/pnx acp", "/opt/bin/pnpx acp",
    "uvx acp", "/opt/homebrew/bin/uvx acp",
    "setup && agy acp", "agy acp >file", "if acp", "'' acp", "exec", "exec acp",
    "exec -a acp", "exec '-l' acp", "exec exec acp", "exec KEY=x acp", "exec if acp",
    "env PATH=/opt/bin:$PATH agy acp", "env PROFILE=$MY_PROFILE agy acp",
    "env acp", "env -i acp", "env KEY=x -$FLAG acp", "/usr/bin/env env acp",
    "exec /usr/bin/env KEY=value /usr/bin/env acp",
    "'exec' acp", "env 'PROFILE=A' acp", "command acp", "'command' acp",
    #""$1" acp"#, "$@ acp", #""${1:-agy}" acp"#, "PROFILE=$* agy acp",
    #"env "PROFILE=${@}" agy acp"#, "PROFILE=$# agy acp", #"env PROFILE="$1" agy acp"#,
    #"PROFILE="$(setup && select-profile)" agy acp"#, "env KEY=`setup` agy acp",
    "$(select-command) acp", #""${PROFILE:-$(setup)}" acp"#, "PROFILE=$((1+2)) agy acp",
    "ag* acp", "$COMMAND acp",
    "PROFILE=$RANDOM agy acp", #"env "PROFILE=$PPID" agy acp"#,
    "./bin/agy acp", "bin/agy acp", "exec '../bin/agy' acp", #""$PWD/bin/agy" acp"#,
    #"env "PROFILE=${PWD}" agy acp"#, "PATH=.:$PATH agy acp", "PATH=./bin:$PATH agy acp",
    "PATH=:/bin agy acp", "PATH=/bin: agy acp", "PATH=/bin::/opt agy acp", "PATH= agy acp",
    "/usr/bin/./env acp", "/usr//bin/env acp", "exec '/usr/bin/../bin/env' acp",
    "'eval' acp", #"e"val" acp"#, "'source' acp", "command . acp", "builtin acp", "trap acp",
    "/usr/bin/time acp", "/usr/bin/nice acp", #""/usr/bin/env${SUFFIX}" acp"#,
    "/bin/sh acp", "'sudo' acp", "exec /bin/exec acp", "/usr/bin/command acp",
    #""$HOME/bin/$PROGRAM" acp"#, "env {KEY,PATH}=./bin:/usr/bin agy acp",
    "env KEY={a..z} agy acp", "env KEY={a,{b,c}} agy acp", "/opt/{a,b}/agy acp",
    "PROFILE=$DIRSTACK agy acp", "PROFILE=$BASH_EXECUTION_STRING agy acp",
    "PROFILE=$BASH agy acp", "PROFILE=$LINENO agy acp", "PROFILE=$ORBE_JOB_OUTPUT agy acp",
    "PROFILE+=A acp", "PATH+=:./bin agy acp",
    "PATH=/opt/$EXTRA_PATH:$PATH agy acp", #"env "PATH=/opt/${EXTRA_PATH}" agy acp"#,
    "PATH=/opt/$PATH agy acp", "PATH=$HOME/bin agy acp",
    #""$HOME/bin/$ORBE_JOB_WORKSPACE/agy" acp"#, #""/opt/${ORBE_JOB_ARTIFACTS}/agy" acp"#,
    "PROFILE=$ORBE_JOB_ARTIFACTS agy acp", #"env "PROFILE=${ORBE_JOB_WORKSPACE}" agy acp"#,
    "env 'PATH=/bin:bin' agy acp", "PATH=$PWD/bin agy acp", "'~/bin/agy' acp",
    "taskpolicy acp", "'osascript' acp", "/usr/sbin/taskpolicy acp", "/usr/bin/osascript acp",
    "open acp", "/usr/bin/open acp", "/bin/ls acp", "/sbin/mount acp", "exec '/usr/bin/open' acp",
    "/opt/homebrew/bin/env acp",
    "/usr/bin/env KEY=value /usr/sbin/taskpolicy acp", "//usr/sbin/screencapture acp",
    "/usr/local/../bin/open acp", "/opt/./../usr/sbin/screencapture acp",
    "/USR/BIN/OSASCRIPT acp", "OsaScript acp", "/Usr/Local/../Bin/Open acp", "EXEC agy acp",
    #""/usr/bin/${UNSET_DIR}/open" acp"#, #""/opt/${UNSET_DIR}/agy" acp"#,
    #""$HOME/${UNSET_DIR}/agy" acp"#, #""$HOME/../../usr/bin/open" acp"#,
    "agy acp --gemini-dir /x", #"agy acp --gemini-dir="$HOME/x""#,
    "agy acp --process-per-session --app-data-dir x", "agy acp --gemini_dir=/x",
    #"agy acp "--${AGY_DIR_OPTION:-gemini-dir}=/tmp/work""#,
    #"agy acp "--$OPTION=/tmp/work""#, #"agy acp "$OPTION""#,
    #"agy acp --log-file "$OPTION""#, "agy acp --add-dir $HOME/work",
    #"agy acp --add-dir "$HOME/work" --gemini-dir "$HOME/profile""#,
    "agy acp --flag=$VALUE", "agy acp prefix$ARGS", "agy acp --flag=$(options)",
  ]

  func testUnsupportedCommandsAndSyntaxErrorsDoNotSelectAnInstalledAdapter() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let adapters = root.appendingPathComponent("adapters")
    let log = root.appendingPathComponent("launches")
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adapters }, baseEnvironment: ["PROFILE": "path", "PROBE_LOG": log.path])
    try Support.makeExecutable(in: bin, name: "agy", body: Self.script)
    let error = HarnessAdapterError.invalidCustomCommand(
      .agy, String(describing: AgentLaunchCommand.SyntaxError.unclosedSingleQuote))
    let invalid = try XCTUnwrap(error.errorDescription)
    for profile in ["path", "managed"] {
      if profile == "managed" {
        try Support.seedManagedBinary(
          in: adapters, seed: .init(kind: .agy, env: ["PROFILE": profile], body: Self.script))
      }
      try Data().write(to: log)
      let control = try fetch(resolver, path: bin.path)
      guard case .loaded(let pools, _) = control.usage else {
        return XCTFail("使用量の取得失敗 \(profile)")
      }
      XCTAssertEqual(pools.map(\.id), [profile])
      XCTAssertEqual(
        try String(contentsOf: log, encoding: .utf8), "\(profile) models\n\(profile) usage --json\n"
      )
      for (custom, reason) in [
        ("agy --mode acp", "設定したカスタムコマンドからモデル候補の取得先を特定できません。"),
        ("agy acp '", invalid),
      ] {
        try Data().write(to: log)
        let result = try fetch(resolver, path: bin.path, custom: custom)
        XCTAssertEqual(result.models, .unavailable(reason))
        XCTAssertEqual(result.usage, .unavailable)
        XCTAssertEqual(try Data(contentsOf: log), Data(), "\(profile) \(custom)")
      }
    }
    let missing = try fetch(resolver, path: bin.path, custom: "'\(root.path)/missing' acp")
    XCTAssertEqual(missing.models, .failed(HarnessMessages.modelProbeExited))
    XCTAssertEqual(missing.usage, .failed)
  }

  @MainActor
  func testWarningUsesTheConnectedPATHWhileStandaloneUsageWaitsForSettledPATH() throws {
    let root = TestScratch.caseDir
    let connected = root.appendingPathComponent("connected")
    let settled = root.appendingPathComponent("settled")
    try Support.makeExecutable(in: connected, name: "agy", body: Self.script)
    try Support.makeExecutable(in: settled, name: "agy", body: "#!/bin/sh\nexit 2\n")
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, pathProvider: { settled.path }, baseEnvironment: ["PROFILE": "A"])
    let reads = LockedBox(0)
    let provider = HarnessStandaloneUsageProvider(
      adapterResolver: resolver,
      pathProvider: {
        reads.mutate { $0 += 1 }
        return settled.path
      }, timeout: 10)
    let store = HarnessUsageStore(provider: provider)
    store.agyAdapterCommandProvider = {
      try? resolver.resolveCommand(for: .agy, customCommand: $0, path: connected.path)
    }
    let commands: [String?] = [nil, "agy acp"]
    for custom in commands {
      let launched = try resolver.resolveCommand(
        for: .agy, customCommand: custom, path: connected.path)
      let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: launched))
      XCTAssertEqual(usage.customAdapterCommand, custom)
      XCTAssertEqual(usage.adapterCommand, launched)
      XCTAssertEqual(usage.command.environment, launched.environment)
      XCTAssertEqual(usage.command.executable, launched.executable)
      let result = try HarnessEngineTestSupport.awaitMain {
        await store.verifyAgyQuotaExhaustion(forModel: nil, workspaceId: UUID(), usage: usage)
      }
      XCTAssertEqual(result, .notExhausted)
      XCTAssertEqual(store.quota(for: .agy).pools.map(\.id), ["a"])
      XCTAssertEqual(reads.get(), 0)
    }
    let outcome = try HarnessEngineTestSupport.awaitMain {
      await provider.fetchStandaloneQuota(for: .agy, customAdapterCommand: "agy acp")
    }
    XCTAssertEqual(outcome.outcome, .failed)
    XCTAssertEqual(
      outcome.adapterCommand,
      try resolver.resolveCommand(for: .agy, customCommand: "agy acp", path: settled.path))
    XCTAssertEqual(reads.get(), 1)
  }

  func testManagedFailuresAndNodeRuntimePreserveResolutionPriority() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    let adapters = root.appendingPathComponent("adapters")
    let resolver = HarnessAdapterResolver(adaptersFolder: { adapters }, pathProvider: { bin.path })
    let settings = EffectiveSettings(SettingsLayer())
    func resolve() -> AgySubcommandResolution {
      resolver.resolveAgyModels(customCommand: nil, path: bin.path)
    }
    XCTAssertEqual(resolve(), .failed(.adapterNotInstalled(.agy)))
    XCTAssertFalse(
      resolver.inspect(for: .agy, settings: settings, installingKinds: []).answersModelProbe)
    XCTAssertTrue(
      resolver.inspect(for: .agy, settings: settings, installingKinds: [.agy]).answersModelProbe)
    try Support.makeExecutable(in: bin, name: "agy")
    try Support.seedManagedBinary(in: adapters, seed: .init(kind: .agy, mode: 0o644))
    guard case .failed(.corruptManagedAdapter(.agy, _)) = resolve() else {
      return XCTFail("実行権限のない管理導入の検出失敗")
    }
    try Support.seedManagedNPX(
      in: adapters, seed: .init(kind: .agy, runtime: .node, args: ["acp"], env: ["KEY": "node"]))
    XCTAssertEqual(resolve(), .failed(.missingNodeRuntime(.agy)))
    let node = try Support.makeExecutable(in: bin, name: "node")
    let launch = try resolver.resolveCommand(for: .agy, settings: settings)
    let entry = try XCTUnwrap(launch.arguments.first)
    guard case .command(let command) = resolve() else { return XCTFail("node の解決失敗") }
    XCTAssertEqual(command.executable, node.path)
    XCTAssertEqual(command.arguments, [entry, "models"])
    XCTAssertEqual(
      HarnessAgyUsageCommand(adapterCommand: launch)?.command.arguments, [entry, "usage", "--json"])
    XCTAssertEqual(command.environment?["KEY"], "node")

    try Support.seedManagedNPX(
      in: adapters,
      seed: .init(
        kind: .agy, binRel: "bin/agy", runtime: .direct, args: ["acp"], env: ["KEY": "direct"],
        mode: 0o755))
    let direct = try resolver.resolveCommand(for: .agy, settings: settings)
    guard case .command(let probe) = resolve() else { return XCTFail("実行ファイルの解決失敗") }
    XCTAssertEqual(probe.executable, direct.executable)
    XCTAssertEqual(probe.arguments, ["models"])
    XCTAssertEqual(probe.environment?["KEY"], "direct")
  }
}
