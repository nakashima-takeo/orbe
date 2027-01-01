import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension HostSwapTests {
  func testSwapRefusalSummariesSeparateTheCauseFromTheReply() {
    typealias Failure = HostSwap.Failure
    XCTAssertEqual(Failure.otherConnections.logPublicSummary, "otherConnections")
    XCTAssertEqual(Failure.readingTimedOut.logPublicSummary, "readingTimedOut")
    XCTAssertEqual(Failure.readingTimedOut.reason, "reading the handover took too long")
    let directory = Failure.temporaryDirectoryCreationFailed(code: EACCES)
    XCTAssertEqual(directory.logPublicSummary, "mkdtemp: \(OrbePaths.posixSummary(EACCES))")
    XCTAssertEqual(directory.reason, "mkdtemp: \(String(cString: strerror(EACCES)))")
    let error: any Error = CocoaError(
      .fileWriteUnknown,
      userInfo: [
        NSFilePathErrorKey: scratch("handover").path, NSUnderlyingErrorKey: POSIXError(.ENOSPC),
      ])
    let handover = Failure.handoverFailed(error)
    XCTAssertEqual(handover.logPublicSummary, "handoverFailed: \(OrbePaths.posixSummary(ENOSPC))")
    XCTAssertEqual(handover.reason, "\(error)")
  }

  func testSwapSpawnFailureKeepsThePathOnlyInTheReply() {
    let executable = HostExecutable(path: scratch("missing").path)
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    do {
      _ = try executable.start(TerminalHostLaunch(paths: paths, mode: .start))
      XCTFail("存在しない実行ファイルの起動に成功")
    } catch {
      XCTAssertEqual(error.logPublicSummary, "spawn: \(OrbePaths.posixSummary(ENOENT))")
      XCTAssertEqual(error.reason, "spawn \(executable.path): \(String(cString: strerror(ENOENT)))")
    }
  }

  func testReportsArrivingDuringTheSwapReachOnlyTheirShellAfterIt() throws {
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    // 元の名前では届かないので、開き直したソケットでは受け取れない。
    let socket = scratch("moved.sock")
    try FileManager.default.moveItem(at: scratch("report.sock"), to: socket)
    var swapped: (id: TerminalID, report: Data)?
    for attempt in 1...Self.swapAttempts where swapped == nil {
      let id = TerminalID(attempt)
      let shell = try show(id, launching: .sh("echo \"id $ORBE_SHELL_ID;\"; exec cat"))
      pumpMain(until: { shell.shellId != nil }, timeout: HostProcess.timeout, "画面: \(shell.text)")
      let reports = try ["other", XCTUnwrap(shell.shellId)].map { shellId in
        Data(#"{"terminal":\#(id.rawValue),"shellId":"\#(shellId)","state":"clear"}"#.utf8)
      }
      shell.close()
      let version = try HostSwapFault("読む間、待つ", commit, "waiting", tried: [])
        .write(to: scratch("version-\(attempt)"))
      var reporters: [HostReporter] = []

      try? FileManager.default.removeItem(at: gate)
      let refusal = try requestSwap(to: version, from: requester) {
        for report in reports {
          reporters.append(try HostReporter(to: socket.path))
          try reporters.last?.write(report)
          reporters.last?.finish()
        }
      }

      if refusal == nil { swapped = (id, reports[1]) }
    }

    let (id, report) = try XCTUnwrap(swapped, "入れ替わらない: \(requester.swapAnswers)")
    let shown = try show(id)
    pumpMain(
      until: { shown.reports == [[.hook(report)]] }, timeout: HostProcess.timeout,
      "そのシェルの報告だけが届く: \(shown.reports)")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: scratch("report.sock").path), "ソケットを開き直している")
  }

  func testAStopArrivingDuringTheSwapEndsTheHostAndItsShells() throws {
    let host = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let shell = try show(Self.counted, launching: .sh("echo \"pid $$;\"; read line"))
    pumpMain(
      until: { shell.shellProcess != nil }, timeout: HostProcess.timeout, "画面: \(shell.text)")
    let process = try XCTUnwrap(shell.shellProcess)
    shell.close()
    let version = try HostSwapFault("読む間、待つ", commit, "waiting", tried: [])
      .write(to: scratch("version"))

    try requestSwap(to: version, from: requester) { requester.send(.stopHost) }

    let end = host.waitForExit()
    XCTAssertEqual(end.reason, .exit)
    XCTAssertEqual(end.status, 0)
    pumpMain(until: { kill(process, 0) != 0 }, timeout: HostProcess.timeout, "シェルが終わる")
    for name in ["host.sock", "report.sock"] {
      XCTAssertFalse(FileManager.default.fileExists(atPath: scratch(name).path), name)
    }
  }

  func testAVersionTakesOverWithTheScreensInTheFormItCanRead() throws {
    _ = try startHost()
    let requester = try requester()
    let commit = try XCTUnwrap(requester.ghosttyCommit)
    let ids = [Self.counted, Self.other]
    let versions = [
      HostSwapFault(
        "1 つの端末の snapshot を読めない", commit, "snapshot",
        tried: [["1": "snapshot", "2": "snapshot"], ["1": "vt", "2": "snapshot"]]),
      HostSwapFault("ghostty のコミットが違う", "other", "none", tried: [["1": "vt", "2": "vt"]]),
    ]
    for id in ids {
      let shell = try show(id, launching: .echo)
      shell.type("first\n")
      shell.waitForText("got first")
      shell.close()
    }

    for (index, version) in versions.enumerated() {
      var refusal: String? = ""
      var executable = scratch("missing")
      // 混んだ Mac では、読み取りの途中で期限が来ることがある。
      for attempt in 0..<Self.swapAttempts where refusal != nil {
        executable = try version.write(to: scratch("version-\(index)-\(attempt)"))
        refusal = try requestSwap(to: executable, from: requester)
      }

      XCTAssertNil(refusal, version.name)
      XCTAssertEqual(try HostSwapFault.tried(by: executable), version.tried, version.name)
      for id in ids {
        let shown = try show(id)
        XCTAssertTrue(shown.text.contains("got first"), "\(version.name): \(shown.text)")
        shown.type("\(index)\n")
        shown.waitForText("got \(index)")
        shown.close()
      }
    }
  }
}

extension HostPeer {
  fileprivate var shellProcess: pid_t? {
    text.firstMatch(of: #/pid (\d+);/#).flatMap { pid_t($0.1) }
  }
}
