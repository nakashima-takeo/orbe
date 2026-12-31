import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class HandoverContractTests: OrbeTestCase {
  private typealias Content = [String: Any]

  private static let screens = Data("vtcopy".utf8)
  private static let handover = """
    {"lock":3,"listener":4,"reportListener":6,"connection":5,"openFileLimit":256,"terminals":[\
    {"terminal":7,"shellId":"shell-1","pty":8,"process":900,\
    "startedAtNanoseconds":1000000000,"stopping":true,\
    "size":{"columns":100,"rows":30,"cellWidth":9,"cellHeight":18},\
    "launchSettings":{"scrollbackLineLimit":1000},"settings":{"cursorStyle":"bar"},\
    "title":"題名","titleSetByProgram":true,"workingDirectory":"/usr","kept":"AP8=",\
    "reports":[{"hook":"e30="},{"hook":"/w=="},\
    {"programStatus":{"state":"blocked","kind":"permission","app":"claude-code",\
    "message":"承認","receivedAt":1.5}}],"programStatusToClear":true,\
    "unwritten":[{"bytes":"dHlwZWQ=","reply":false},{"bytes":"G1swbg==","reply":true}],\
    "screen":{"encoding":"vt","offset":0,"length":2}},\
    {"terminal":9,"pty":10,"process":901,\
    "screen":{"encoding":"snapshot","offset":2,"length":4}}],\
    "descriptors":[3,4,6,5,8,10]}
    """

  func testTheLaunchArgumentsKeepThePublishedForm() {
    let paths = TerminalHostPaths(stateDirectory: URL(fileURLWithPath: "/state", isDirectory: true))
    let launches: [(mode: TerminalHostLaunch.Mode, arguments: [String])] = [
      (.start, ["--state-dir", "/state"]),
      (.resume(handover: 7), ["--state-dir", "/state", "--handover", "7"]),
      (
        .check(handover: 7, report: 8),
        ["--state-dir", "/state", "--handover", "7", "--check", "8"]
      ),
    ]
    for (mode, arguments) in launches {
      let launch = TerminalHostLaunch(paths: paths, mode: mode)
      XCTAssertEqual(launch.arguments, arguments)
      XCTAssertEqual(TerminalHostLaunch(commandLine: ["host"] + arguments), launch)
      XCTAssertNil(
        TerminalHostLaunch(commandLine: ["host"] + arguments + ["--later", "9"]),
        "知らない引数: \(arguments)")
    }
  }

  func testTheHandoverKeepsThePublishedForm() throws {
    let published = try content(of: Data(Self.handover.utf8))

    let handover = try XCTUnwrap(read(published))
    let written = try contents(of: handover)

    XCTAssertEqual(missing(from: written.content, of: published), [])
    XCTAssertEqual(handover.terminals.map(\.shell.id), ["shell-1", nil])
    XCTAssertEqual(written.screens, Self.screens)
  }

  func testAnUnreadableItemFallsBackUnlessAShellOrTheHostWouldBeLost() throws {
    // ほかの項目から決まる一覧なので、項目を欠くと中身も変わる。
    let published = try content(of: Data(Self.handover.utf8)).filter { $0.key != "descriptors" }
    var extended = changingFirstTerminal(of: published) { $0["added"] = ["later": 1] }
    extended["added"] = ["later": 1]
    XCTAssertNotNil(read(extended), "知らない項目")

    for name in ["lock", "listener"] {
      XCTAssertNil(read(published.filter { $0.key != name }), name)
    }
    for name in ["reportListener", "connection", "openFileLimit"] {
      try expectFallback(published.filter { $0.key != name }, of: name, in: published)
      try expectFallback(published.merging([name: Content()]) { $1 }, of: name, in: published)
    }
    for name in ["terminal", "pty", "process"] {
      XCTAssertNil(read(changingFirstTerminal(of: published) { $0[name] = nil }), name)
    }
    for name in [
      "shellId", "startedAtNanoseconds", "stopping", "size", "launchSettings", "settings",
      "title", "titleSetByProgram", "workingDirectory", "kept", "reports",
      "programStatusToClear", "unwritten",
    ] {
      for value in [nil, Content()] {
        try expectFallback(
          changingFirstTerminal(of: published) { $0[name] = value }, of: name, in: published)
      }
    }
  }

  func testOnlyTheReceivedDescriptorsThatNoItemUsesAreClosedOnTakingOver() throws {
    let lists: [(name: String, list: ([Int32]) -> Any?)] = [
      ("一覧がある", { $0 }), ("一覧が無い", { _ in nil }), ("一覧の型が違う", { _ in Content() }),
    ]
    for (index, (name, list)) in lists.enumerated() {
      let pipes = (0..<6).map { _ in pipe() }
      let received = pipes.map(\.write)
      var content: Content = [
        "lock": received[0], "listener": received[1], "reportListener": received[2],
        "connection": received[3],
        "terminals": [["terminal": 7, "pty": received[4], "process": 900]],
      ]
      content["descriptors"] = list(received)
      func closed() -> [Int] { pipes.indices.filter { isWriterClosed(of: pipes[$0].read) } }

      _ = HandoverCheck.readsEveryScreen(
        in: try file(content), reportingTo: FileHandle.nullDevice)
      XCTAssertEqual(closed(), [], "\(name): 試しの読み込み")
      let handover = try XCTUnwrap(read(content), name)
      received.forEach { _ = fcntl($0, F_SETFD, 0) }
      handover.takeDescriptors()

      XCTAssertEqual(closed(), index == 0 ? [5] : [], name)
      let open = Set(pipes.indices).subtracting(closed())
      XCTAssertEqual(
        received.prefix(5).map { fcntl($0, F_GETFD) }, Array(repeating: FD_CLOEXEC, count: 5),
        "\(name): 使うファイルが、この後に起動するシェルへ渡る")
      pipes.forEach { close($0.read) }
      open.forEach { close(pipes[$0].write) }
    }
  }

  func testAHandoverWithADamagedTerminalListOrScreenIsUnreadable() throws {
    let published = try content(of: Data(Self.handover.utf8))

    XCTAssertEqual(read(published.filter { $0.key != "terminals" })?.terminals.count, 0)
    XCTAssertNil(read(published.merging(["terminals": Content()]) { $1 }), "配列でない terminals")
    for name in ["encoding", "offset", "length"] {
      for value in [nil, Content()] {
        let changed = changingFirstTerminal(of: published) { terminal in
          var screen = terminal["screen"] as? Content ?? [:]
          screen[name] = value
          terminal["screen"] = screen
        }
        XCTAssertNil(read(changed), "screen の \(name)")
      }
    }
  }

  func testTheCheckReportsTheTerminalsWhoseScreensItCannotRead() throws {
    let content = try content(
      of: Data(
        """
        {"lock":3,"listener":4,"terminals":[\
        {"terminal":7,"pty":8,"process":900,"screen":{"encoding":"vt","offset":0,"length":2}},\
        {"terminal":8,"pty":9,"process":901},\
        {"terminal":9,"pty":10,"process":902,\
        "screen":{"encoding":"snapshot","offset":2,"length":4}},\
        {"terminal":10,"pty":11,"process":903,\
        "screen":{"encoding":"later","offset":0,"length":2}},\
        {"terminal":11,"pty":12,"process":904,\
        "screen":{"encoding":"vt","offset":-1,"length":2}},\
        {"terminal":12,"pty":13,"process":905,\
        "screen":{"encoding":"vt","offset":2,"length":-1}},\
        {"terminal":13,"pty":14,"process":906,\
        "screen":{"encoding":"vt","offset":5,"length":2}}]}
        """.utf8))
    let report = Pipe()

    let isReadable = HandoverCheck.readsEveryScreen(
      in: try file(content), reportingTo: report.fileHandleForWriting)
    try report.fileHandleForWriting.close()

    XCTAssertFalse(isReadable)
    let lines = try XCTUnwrap(report.fileHandleForReading.readToEnd())
    XCTAssertEqual(
      String(bytes: lines, encoding: .utf8)?.components(separatedBy: "\n").sorted(),
      [
        "", "begin 10", "begin 11", "begin 12", "begin 13", "begin 7", "begin 8", "begin 9",
        "end 7", "end 8",
      ])
  }

  func testAHostTakesOverFromAVersionWithoutReportsEvenIfItCannotOpenTheReportSocket() throws {
    for canOpen in [true, false] {
      let folder = TestScratch.caseDir.appendingPathComponent("\(canOpen)", isDirectory: true)
      let paths = TerminalHostPaths(stateDirectory: folder)
      try FileManager.default.createDirectory(
        atPath: canOpen ? folder.path : paths.reportSocket, withIntermediateDirectories: true)
      let lock = Darwin.open(
        folder.appendingPathComponent("terminal-host.lock").path, O_RDWR | O_CREAT | O_CLOEXEC,
        0o600)
      let listener = try UnixSocket.listen(at: paths.socket)
      let shell = try RunningShell.launch(.echo, size: HostedShell.size)
      let unknown = pipe()
      let descriptors = [lock, listener, shell.pty, unknown.write]
      let file = try file([
        "lock": lock, "listener": listener, "descriptors": descriptors,
        "terminals": [["terminal": 1, "pty": shell.pty, "process": shell.pid]],
      ])

      let host = try HostExecutable(path: ControlProcess.executable("orbe-terminal-host").path)
        .start(
          TerminalHostLaunch(paths: paths, mode: .resume(handover: file.fileDescriptor)),
          passing: [file.fileDescriptor] + descriptors)
      defer {
        host.kill()
        kill(shell.pid, SIGKILL)
        waitpid(shell.pid, nil, 0)
        close(unknown.read)
      }
      descriptors.forEach { close($0) }

      let peer = try HostPeer.reaching(URL(fileURLWithPath: paths.socket))
      peer.send(.open(TerminalID(1)))
      peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
      peer.type("typed\n")
      peer.waitForText("got typed")
      XCTAssertTrue(isWriterClosed(of: unknown.read), "使わないファイルを開いたままにしている")
      if canOpen {
        let report = Data(#"{"terminal":1,"state":"working"}"#.utf8)
        try HostReporter.send(report, to: paths.reportSocket)
        pumpMain(
          until: { peer.reports == [[.hook(report)]] }, timeout: HostProcess.timeout, "報告が届く")
      }
    }
  }

  private func pipe() -> (read: Int32, write: Int32) {
    var ends: [Int32] = [0, 0]
    XCTAssertEqual(Darwin.pipe(&ends), 0)
    for end in ends { XCTAssertEqual(fcntl(end, F_SETFD, FD_CLOEXEC), 0) }
    return (ends[0], ends[1])
  }

  private func isWriterClosed(of reader: Int32) -> Bool {
    var target = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
    return poll(&target, 1, 0) == 1
  }

  private func expectFallback(
    _ changed: Content, of name: String, in published: Content, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let handover = try XCTUnwrap(read(changed), name, file: file, line: line)
    let written = try contents(of: handover)
    let differences = missing(from: written.content, of: published)
    XCTAssertTrue(
      differences.allSatisfy { $0.components(separatedBy: ".").contains(name) },
      "\(name): \(differences)",
      file: file, line: line)
    XCTAssertFalse(differences.isEmpty, name, file: file, line: line)
  }

  private func changingFirstTerminal(
    of handover: Content, _ change: (inout Content) -> Void
  ) -> Content {
    var handover = handover
    var terminals = handover["terminals"] as? [Content] ?? []
    change(&terminals[0])
    handover["terminals"] = terminals
    return handover
  }

  private func read(_ content: Content) -> Handover? {
    (try? file(content)).flatMap(Handover.init(readingFrom:))
  }

  private func file(_ content: Content) throws -> FileHandle {
    let content = try JSONSerialization.data(withJSONObject: content)
    let file = TestScratch.caseDir.appendingPathComponent("handover")
    let length = withUnsafeBytes(of: UInt64(content.count).littleEndian) { Data($0) }
    try (length + content + Self.screens).write(to: file)
    return try FileHandle(forReadingFrom: file)
  }

  private func contents(of handover: Handover) throws -> (content: Content, screens: Data) {
    let file = try handover.write()
    let length = try XCTUnwrap(file.read(upToCount: 8)).enumerated()
      .reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    let content = try content(of: XCTUnwrap(file.read(upToCount: length)))
    return (content, try file.readToEnd() ?? Data())
  }

  private func content(of json: Data) throws -> Content {
    try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Content)
  }

  private func missing(from written: Any?, of published: Any, at path: String = "") -> [String] {
    switch published {
    case let published as Content:
      let written = written as? Content
      return published.flatMap { missing(from: written?[$0], of: $1, at: "\(path).\($0)") }
    case let published as [Any]:
      let written = written as? [Any] ?? []
      return published.enumerated().flatMap { index, value in
        missing(
          from: index < written.count ? written[index] : nil, of: value, at: "\(path).\(index)")
      }
    default: return written as? NSObject == published as? NSObject ? [] : [path]
    }
  }
}
