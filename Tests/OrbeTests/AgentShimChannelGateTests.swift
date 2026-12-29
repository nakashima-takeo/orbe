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
    reportBin = work.appendingPathComponent("orbe-report")
    let script = """
      #!/bin/sh
      { echo "args:$*"; echo "stdin:$(cat)"; } > "\(reportLog.path)"
      """
    try Data(script.utf8).write(to: reportBin)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: reportBin.path)
  }

  private func runShim(
    bundleId: String?, withReportBin: Bool = true, relative: Bool = false
  ) throws -> Result {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    let shim =
      relative
      ? "./hooks/orbe-agent-status.sh"
      : pluginRoot.appendingPathComponent("hooks/orbe-agent-status.sh").path
    process.arguments = [shim, "claude", "working"]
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
}
