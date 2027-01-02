import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgyProbeTests {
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

    _ = try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "-i", body: Self.script)
    let optionCommands = [
      "env -S\"PROFILE=A /bin/sh\" \(ShellWord.quoted(agy.path)) acp",
      "env -C/tmp \(ShellWord.quoted(agy.path)) acp",
      "exec -a/foo \(ShellWord.quoted(agy.path)) acp",
      "env -i acp",
      "exec -i acp",
    ]
    for command in optionCommands {
      let optionLaunch = try resolver.resolveCommand(
        for: .agy, customCommand: command, path: "\(bin.path):/usr/bin")
      XCTAssertNil(optionLaunch.agyLaunch?.executable, command)
      XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: optionLaunch), command)
      XCTAssertFalse(
        supportsProbe(command, path: "\(bin.path):/usr/bin", resolver: resolver), command)
    }
  }

  func testEnvironmentLauncherRejectsIntermediateSymlinkDisguisedAsUsrBinEnv() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy", body: Self.script)
    let fakeRoot = root.appendingPathComponent("fake-root")
    let fakeNestedEnv = try HarnessAdapterTestSupport.makeExecutable(
      in: fakeRoot.appendingPathComponent("usr/bin"), name: "env")
    let splitLink = root.appendingPathComponent("deep/link")
    let depth = splitLink.path.split(separator: "/").count
    var targetDir = fakeRoot
    for index in 0..<depth {
      targetDir = targetDir.appendingPathComponent("d\(index)")
    }
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: splitLink.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: splitLink.path, withDestinationPath: targetDir.path)
    let traversalPath = splitLink.path + String(repeating: "/..", count: depth) + "/usr/bin/env"
    XCTAssertEqual(
      HarnessAdapterPathValidator.canonicalRealPathWithErrno(traversalPath).path,
      HarnessAdapterPathValidator.canonicalRealPathWithErrno(fakeNestedEnv.path).path)
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let traversal = "\(traversalPath) PROFILE=A agy acp"
    let traversalLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: traversal, path: "\(bin.path):/usr/bin")
    XCTAssertNil(traversalLaunch.agyLaunch?.executable)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: traversalLaunch))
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
    let absAgy = try HarnessAdapterTestSupport.makeExecutable(in: absDir, name: "agy")
    let relativeEnvPath = "\(absDir.path):relative"
    let expandedCommand =
      "PATH=\(ShellWord.quoted(absDir.path)):$PATH \(ShellWord.quoted(absAgy.path)) acp"
    let expanded = try resolver.resolveCommand(
      for: .agy, customCommand: expandedCommand, path: relativeEnvPath)
    XCTAssertNotNil(expanded.agyLaunch?.executable)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: expanded))
    XCTAssertFalse(supportsProbe(expandedCommand, path: relativeEnvPath, resolver: resolver))
  }

  func testEnvEqualsCommandAndPathAppendLeaveExecutableUnresolvedAndCliDirNameScopesByCwd() throws {
    let root = TestScratch.caseDir
    let bin = root.appendingPathComponent("bin")
    _ = try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy", body: Self.script)
    _ = try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "=agy", body: Self.script)
    let dirWithEquals = root.appendingPathComponent("dir=1")
    let equalsPathAgy = try HarnessAdapterTestSupport.makeExecutable(
      in: dirWithEquals, name: "agy", body: Self.script)
    let path = "\(bin.path):/usr/bin"
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })

    for command in [
      "env =agy acp",
      "env \(ShellWord.quoted(equalsPathAgy.path)) acp",
      "PATH+=:/opt/a PATH=/opt/b:$PATH agy acp",
    ] {
      let launch = try resolver.resolveCommand(for: .agy, customCommand: command, path: path)
      XCTAssertNil(launch.agyLaunch?.executable, command)
      XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: launch), command)
      XCTAssertFalse(supportsProbe(command, path: path, resolver: resolver), command)
    }

    let cliDirLaunch = try resolver.resolveCommand(
      for: .agy, customCommand: "agy acp --cli_dir_name ./work", path: path)
    XCTAssertNil(HarnessAgyUsageCommand(adapterCommand: cliDirLaunch))
    let scopedA = cliDirLaunch.inDirectory(root.appendingPathComponent("wsA").path)
    let scopedB = cliDirLaunch.inDirectory(root.appendingPathComponent("wsB").path)
    XCTAssertFalse(scopedA.hasSameTarget(as: scopedB))
  }
}
