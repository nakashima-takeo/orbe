import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentShimChannelGateTests: OrbeTestCase {
  private static let otherChannel = "dev.orbe.app.other"

  private struct Result {
    let exitCode: Int32
    let delegated: String?
  }

  private var work: URL!
  private var pluginRoot: URL!
  private var reportBin: URL!
  private var reportLog: URL!

  override func setUpWithError() throws {
    work = TestScratch.caseDir
      .appendingPathComponent("AgentShimChannelGateTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    pluginRoot = try ControlProcess.stagePlugin()
    reportLog = work.appendingPathComponent("report.log")
    reportBin = try stageProgram("orbe-report")
  }

  private func stageProgram(_ name: String) throws -> URL {
    let program = work.appendingPathComponent(name)
    let script = """
      #!/bin/sh
      { echo "\(name)"; echo "args:$*"; echo "stdin:$(cat)"; } > "\(reportLog.path)"
      """
    try Data(script.utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    return program
  }

  private func runShim(
    _ name: String = "orbe-agent-status.sh", _ arguments: [String] = ["claude", "working"],
    bundleId: String?, withReportBin: Bool = true, relative: Bool = false
  ) throws -> Result {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    let shim =
      relative
      ? "./hooks/\(name)" : pluginRoot.appendingPathComponent("hooks/\(name)").path
    process.arguments = [shim] + arguments
    process.currentDirectoryURL = relative ? pluginRoot : work
    var env = ["PATH": "/usr/bin:/bin"]
    if withReportBin { env["ORBE_REPORT_BIN"] = reportBin.path }
    if let bundleId { env["ORBE_BUNDLE_ID"] = bundleId }
    process.environment = env
    let stdin = Pipe()
    process.standardInput = stdin
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    stdin.fileHandleForWriting.write(Data(#"{"session_id":"s1"}"#.utf8))
    try process.run()
    try stdin.fileHandleForWriting.close()
    process.waitUntilExit()
    return Result(
      exitCode: process.terminationStatus,
      delegated: try? String(contentsOf: reportLog, encoding: .utf8))
  }

  func testWithoutReportBinaryDoesNotDelegate() throws {
    let result = try runShim(bundleId: StateDir.channelBundleId, withReportBin: false)
    XCTAssertNil(result.delegated)
    XCTAssertEqual(result.exitCode, 0)
  }

  func testMatchingChannelDelegatesWithArgumentsAndStdin() throws {
    let result = try runShim(bundleId: StateDir.channelBundleId)
    XCTAssertEqual(result.exitCode, 0)
    let delegated = try XCTUnwrap(result.delegated)
    XCTAssertTrue(delegated.contains("args:claude working"), delegated)
    XCTAssertTrue(delegated.contains(#"stdin:{"session_id":"s1"}"#), delegated)
  }

  func testMismatchedChannelDoesNotDelegate() throws {
    let result = try runShim(bundleId: Self.otherChannel)
    XCTAssertNil(result.delegated)
    XCTAssertEqual(result.exitCode, 0)
  }

  func testMatchingChannelDelegatesOnRelativeInvocation() throws {
    let result = try runShim(bundleId: StateDir.channelBundleId, relative: true)
    XCTAssertEqual(result.exitCode, 0)
    XCTAssertNotNil(result.delegated)
  }

  func testMismatchedChannelDoesNotDelegateOnRelativeInvocation() throws {
    let result = try runShim(bundleId: Self.otherChannel, relative: true)
    XCTAssertNil(result.delegated)
    XCTAssertEqual(result.exitCode, 0)
  }

  func testMissingChannelDelegates() throws {
    try FileManager.default.removeItem(at: pluginRoot.appendingPathComponent("channel"))
    let result = try runShim(bundleId: Self.otherChannel)
    XCTAssertNotNil(result.delegated)
  }

  func testMissingBundleIdDelegates() throws {
    let result = try runShim(bundleId: nil)
    XCTAssertNotNil(result.delegated)
  }

  func testTheRequestShimDelegatesToTheProgramNextToTheReporter() throws {
    func run(on channel: String) throws -> Result {
      try runShim("orbe-agent-request.sh", ["claude"], bundleId: channel)
    }
    let missing = try run(on: StateDir.channelBundleId)
    XCTAssertNil(missing.delegated, "前の版の Orbe には orbe-request が無い")
    XCTAssertEqual(missing.exitCode, 0)

    _ = try stageProgram("orbe-request")
    let other = try run(on: Self.otherChannel)
    XCTAssertNil(other.delegated)
    XCTAssertEqual(other.exitCode, 0)

    let matching = try run(on: StateDir.channelBundleId)
    XCTAssertEqual(
      matching.delegated, "orbe-request\nargs:claude\nstdin:{\"session_id\":\"s1\"}\n")
    XCTAssertEqual(matching.exitCode, 0)
  }
}
