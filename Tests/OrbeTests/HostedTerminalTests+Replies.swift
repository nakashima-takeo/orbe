import OrbeTerminalCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

extension HostedTerminalTests {
  func testRequestsForTheScreenSideAreLeftUnanswered() throws {
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()
    let clipboardRequests =
      "\u{1b}]52;c;?\u{7}\u{1b}]52;c;aGk=\u{7}\u{1b}]5522;type=read;dGV4dC9wbGFpbg==\u{1b}\\"

    let answer = try probe.ask(clipboardRequests, typing: shell.type)

    XCTAssertEqual(answer.reply, "\u{1b}[0n")
  }

  func testSynchronizedOutputLeftOpenEndsByItself() throws {
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()
    let begin = "\u{1b}[?2026h"
    let query = "\u{1b}[?2026$p"

    let started = try probe.ask(begin + query, typing: shell.type)

    XCTAssertTrue(started.reply.hasPrefix("\u{1b}[?2026;1$y"), started.reply.debugDescription)
    pumpMain(
      until: {
        (try? probe.ask(query, typing: shell.type))?.reply.hasPrefix("\u{1b}[?2026;2$y") == true
      }, "同期出力が打ち切られる")
  }

  func testRepliesLeftUnreadAreDroppedWholeWhileInputIsKept() throws {
    struct Received: Decodable {
      let reply: String
      let whileUnread: String
      let afterwards: String
    }
    let limit = 1024 * 1024
    let input = String(repeating: "typed", count: 100)
    let gate = TestScratch.caseDir.appendingPathComponent("gate")
    let file = TestScratch.caseDir.appendingPathComponent("received")
    let shell = try host(
      .python(
        """
        import json, os, signal, sys, time, tty
        gate, file, limit, typed = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
        query, end = b"\\x1b]4;1;?\\x07", b"\\x07"
        signal.alarm(120)

        def read_until(end):
            data = bytearray()
            while not data.endswith(end):
                data += os.read(0, 65536)
            return data.decode()

        def ask():
            os.write(1, query)
            return read_until(end)

        tty.setraw(0)
        reply = ask()
        sys.stdout.buffer.write(query * (limit * 5 // 4 // len(reply)) + b"unread")
        sys.stdout.flush()
        while not os.path.exists(gate):
            time.sleep(0.01)
        while_unread = read_until(typed.encode())
        with open(file, "w") as output:
            json.dump({"reply": reply, "whileUnread": while_unread, "afterwards": ask()}, output)
        """, gate.path, file.path, "\(limit)", input))

    shell.waitForText("unread")
    shell.type(input)
    try Data().write(to: gate)
    shell.waitForExit()

    let received = try JSONDecoder().decode(Received.self, from: Data(contentsOf: file))
    let reply = Array(received.reply.utf8)
    let replies = Array(received.whileUnread.utf8.dropLast(input.utf8.count))
    let alreadyInPty = 64 * 1024
    XCTAssertTrue(
      (limit - reply.count...limit + alreadyInPty).contains(replies.count), "\(replies.count) バイト")
    XCTAssertTrue(
      replies == Array(repeatElement(reply, count: replies.count / reply.count).joined()),
      "途中で切れた応答がある")
    XCTAssertEqual(received.afterwards, received.reply, "読み終えた後の応答")
  }

  func testASizeTheScreenCannotTakeIsIgnored() throws {
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()
    let original = HostedShell.size

    for (columns, rows) in [(0, original.rows + 1), (original.columns + 1, 0)] {
      shell.terminal.resize(
        TerminalSize(columns: columns, rows: rows, cellWidth: 8, cellHeight: 16))
      let answer = try probe.ask("\u{1b}[18t", typing: shell.type)

      let name = "\(columns) 列 \(rows) 行"
      XCTAssertEqual(answer.columns, Int(original.columns), name)
      XCTAssertEqual(answer.rows, Int(original.rows), name)
      XCTAssertEqual(
        answer.reply, "\u{1b}[8;\(original.rows);\(original.columns)t\u{1b}[0n", name)
    }
  }

  func testTheSameSizeIsNotReportedAgain() throws {
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()
    let report = try probe.ask("\u{1b}[?2048h", typing: shell.type).reply
    XCTAssertTrue(report.hasPrefix("\u{1b}[48;"), "前提: 大きさを報告する \(report.debugDescription)")

    shell.terminal.resize(HostedShell.size)

    XCTAssertEqual(try probe.ask("", typing: shell.type).reply, "\u{1b}[0n")
  }

  func testASizeReportArrivesAfterTheSizeChanges() throws {
    let shell = try host(
      .python(
        """
        import fcntl, os, signal, struct, termios, tty
        signal.alarm(120)
        tty.setraw(0)
        os.write(1, b"\\x1b[?2048h")
        while True:
            report = b""
            while not report.endswith(b"t"):
                report += os.read(0, 4096)
            columns = struct.unpack("4H", fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8)))[1]
            os.write(1, b"actual %d, reported %s.\\r\\n" % (columns, report.split(b";")[2]))
        """))
    let original = HostedShell.size
    let columns = (original.columns...original.columns + 60)

    shell.waitForText("reported \(original.columns).")
    for columns in columns.dropFirst() {
      shell.terminal.resize(
        TerminalSize(columns: columns, rows: original.rows, cellWidth: 8, cellHeight: 16))
      shell.waitForText("reported \(columns).")
    }

    XCTAssertEqual(
      shell.text().split(separator: "\n").map(String.init),
      columns.map { "actual \($0), reported \($0)." })
  }

  func testImagesInFilesAreReceived() throws {
    let folder = TestScratch.caseDir
    TestEnvironment.set(["TMPDIR": folder.path + "/"])
    let image = folder.appendingPathComponent("tty-graphics-protocol-image")
    let path = Data(image.path.utf8).base64EncodedString()
    try Data([1, 2, 3]).write(to: image)
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()

    for (medium, isDeleted) in [("f", false), ("t", true)] {
      let answer = try probe.ask(
        "\u{1b}_Gi=31,s=1,v=1,a=q,f=24,t=\(medium);\(path)\u{1b}\\", typing: shell.type)

      XCTAssertEqual(answer.reply, "\u{1b}_Gi=31;OK\u{1b}\\\u{1b}[0n", "t=\(medium)")
      XCTAssertEqual(!FileManager.default.fileExists(atPath: image.path), isDeleted, "t=\(medium)")
    }
  }
}
