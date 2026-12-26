import OrbeTerminalCore
import OrbeTerminalHost
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HostedTerminalTests {
  func testAShellSeesTheSameSurroundingsAsInATab() throws {
    let hostOnlyVariable = "ORBE_TEST_HOST_ONLY"
    let randomPerSurface = "GHOSTTY_SURFACE_ID"
    try useUserConfig("input = raw:typed at launch\\n\n")
    let folder = try folderWithEscapedCharacters()

    let pair = try openProbes(in: folder, readsLaunchInput: true) {
      TestEnvironment.set([hostOnlyVariable: "1"])
    }
    let tab = try pair.tabProbe.surroundings()
    let host = try pair.hostProbe.surroundings()

    let names = Set(tab.environment.keys).union(host.environment.keys)
    XCTAssertTrue(names.isSuperset(of: ["ORBE_TAB", "ZDOTDIR"]), "前提: タブに渡す環境変数が入っている")
    XCTAssertEqual(
      names.filter { tab.environment[$0] != host.environment[$0] }
        .filter { $0 != randomPerSurface }.sorted(),
      [], "値か有無が違う環境変数の名前")
    XCTAssertTrue(host.folder.hasSuffix("/作業 100% #1?"), host.folder)
    XCTAssertEqual(host.folder, tab.folder)
    XCTAssertEqual(host.launchInput, "typed at launch\n")
    XCTAssertEqual(host.launchInput, tab.launchInput)
    XCTAssertTrue(tab.ownsTerminal && host.ownsTerminal, "制御端末を持ち、フォアグラウンドで動く")
    XCTAssertEqual(host.terminalModes, tab.terminalModes)
    XCTAssertEqual(host.openFiles, tab.openFiles)
    XCTAssertEqual(host.ignoredSignals, tab.ignoredSignals)
    XCTAssertEqual(host.blockedSignals, tab.blockedSignals)
  }

  func testOutputLeavesTheSameScreenTitleAndFolderAsInATab() throws {
    try useUserConfig("scrollback-limit-lines = 100\n")
    let initialFolder = try folderWithEscapedCharacters()
    let pair = try openProbes(in: initialFolder)
    let columns = Int(pair.tab.size.columns)
    let folders = [
      "file://localhost/tmp/a%20b%23c%25d", "kitty-shell-cwd://localhost/tmp/e%20f#g?h i",
      "file://other.example/tmp/remote", "file://localhost/tmp/bad%zz", "",
    ]
    let titles = ["日本語 title", String(repeating: "t", count: 256), ""]
      .map { "\u{1b}]2;\($0)\u{7}" }
    let reports =
      titles + folders.map { "\u{1b}]7;\($0)\u{7}" } + titles
      + ["\u{1b}]7;file://localhost/tmp/untitled\u{7}"] + titles + ["\u{1b}]2;titled\u{7}"]
    let output =
      (1...3000).map { "line \($0)\r\n" }.joined()
      + String(repeating: "折り返し wrapped ", count: columns / 4)
      + "\r\ntrailing   \r\n👩‍👩‍👧 👨🏽‍💻 e\u{301}|\r\n\ttab\u{1b}[5Gover\r\n" + reports.joined() + "end"

    _ = try pair.ask(output)
    expectSameState(pair, "出力の後", lastTitle: "titled")
    XCTAssertTrue(
      pair.host.reported.titles.contains(initialFolder), "空のタイトルが届くと、起動時の作業フォルダーをタイトルにする")
    let history = pair.host.text()
    XCTAssertTrue(
      history.contains("line 3000\n") && !history.contains("line 1\n"), "前提: 履歴の上限を超えている")

    pair.tab.clear()
    pair.host.terminal.clear()
    pumpMain(until: { !pair.tab.text(scrollback: true).contains("line 3000") }, "タブの消去が済む")
    expectSameState(pair, "消去の後", lastTitle: "titled")

    pair.tab.reset()
    pair.host.terminal.reset()
    _ = try pair.ask(
      "\u{1b}]7;file://localhost/tmp/after\u{7}\u{1b}]2;titled again\u{7}after reset")
    expectSameState(pair, "リセットの後", lastTitle: "titled again")
    XCTAssertEqual(
      pair.host.text().trimmingCharacters(in: .whitespacesAndNewlines), "after reset")
  }

  func testQuestionsFromProgramsAreAnsweredAsInATab() throws {
    try stageCuratedDefaults()
    try useUserConfig(
      """
      grapheme-width-method = legacy
      cursor-style = underline
      cursor-style-blink = false
      foreground = #112233
      background = #445566
      cursor-color = #778899
      palette = 1=#aabbcc
      image-storage-limit = 0
      title-report = true
      vt-xt-checksum-report = true
      vt-xt-checksum-extension = no-negate
      clipboard-write = deny

      """)
    let pair = try openProbes()
    pair.tab.setColorScheme(.dark)
    pair.tab.setVisible(false)
    try expectSameAnswers(pair, "起動時の設定")

    try useUserConfig("title-report = true\n")
    pair.tab.setColorScheme(.light)
    pair.host.terminal.apply(HostedShell.settings(.light))
    pair.tab.setVisible(true)
    pair.host.terminal.setVisible(true)
    let original = pair.tab.size
    pair.tab.shrink()
    pumpMain(until: { pair.tab.size != original }, "タブの大きさが変わる")
    pair.host.terminal.resize(pair.tab.size)
    pumpMain(
      until: {
        (try? pair.tabProbe.ask("", typing: pair.tab.type))?.columns
          == Int(pair.tab.size.columns)
      }, "タブのシェルに新しい大きさが届く")
    try expectSameAnswers(pair, "設定・配色・表示の有無・大きさを変えた後")
  }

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

  func testStoppingEndsTheSameProcessesAsClosingATab() throws {
    let tabJobs = try JobSet(named: "tab")
    let hostJobs = try JobSet(named: "host")
    let tab = try TabShell(tabJobs.command, in: "/usr")
    let host = try host(tab.shellLaunch(running: hostJobs.command), size: tab.size)
    try tabJobs.waitUntilStarted()
    try hostJobs.waitUntilStarted()

    try tab.close()
    host.terminal.stop()

    host.waitForExit()
    XCTAssertEqual(host.exits.count, 1)
    let afterTab = try tabJobs.survivors()
    let afterHost = try hostJobs.survivors()
    XCTAssertEqual(afterTab, ["background", "nohup", "session"], "タブ")
    XCTAssertEqual(afterHost, afterTab, "端末ホスト")
  }

  private func expectSameState(
    _ pair: TabAndHost, _ moment: String, lastTitle: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    pumpMain(
      until: { pair.tab.reported.titles.last == lastTitle }, "\(moment): タブに最後の通知が届く",
      file: file, line: line)
    let (host, tab) = (pair.host.reported, pair.tab.reported)
    XCTAssertEqual(host.titles, tab.titles, "\(moment): タイトル", file: file, line: line)
    XCTAssertEqual(host.folders, tab.folders, "\(moment): 作業フォルダー", file: file, line: line)
    for scrollback in [true, false] {
      XCTAssertEqual(
        pair.host.text(scrollback: scrollback), pair.tab.text(scrollback: scrollback),
        "\(moment): \(scrollback ? "履歴全体" : "最新の画面")", file: file, line: line)
    }
  }

  private func expectSameAnswers(
    _ pair: TabAndHost, _ moment: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    struct Question {
      let name: String
      let output: String
      var replyEnd: String?
    }
    let image = "i=31,s=1,v=1,a=q,f=24"
    let questions = [
      Question(name: "端末の種類", output: "\u{1b}[c\u{1b}[>c"),
      Question(name: "端末の版と名前", output: "\u{1b}[>q\u{1b}P+q544e\u{1b}\\"),
      Question(name: "大きさ", output: "\u{1b}[14t\u{1b}[16t\u{1b}[18t"),
      Question(
        name: "配色", output: "\u{1b}]4;1;?\u{7}\u{1b}]10;?\u{7}\u{1b}]11;?\u{7}\u{1b}]12;?\u{7}"),
      Question(name: "配色の明暗", output: "\u{1b}[?996n", replyEnd: "n"),
      Question(name: "表示の有無", output: "\u{1b}[?998n", replyEnd: "n"),
      Question(name: "文字幅の数え方", output: "\u{1b}[?2027$p"),
      Question(name: "カーソルの形", output: "\u{1b}P$q q\u{1b}\\"),
      Question(name: "タイトル", output: "\u{1b}]2;title\u{7}\u{1b}[21t", replyEnd: "\u{1b}\\"),
      Question(name: "画面のチェックサム", output: "\u{1b}[H\u{1b}[1mA\u{1b}[m\u{1b}[1;1;1;1;1;2*y"),
      Question(name: "画像の受け取り", output: "\u{1b}_G\(image);AAAA\u{1b}\\"),
    ]
    for question in questions {
      let answers = try pair.ask(question.output, until: question.replyEnd)
      let name = "\(moment): \(question.name)"
      XCTAssertEqual(answers.host.reply, answers.tab.reply, name, file: file, line: line)
      XCTAssertEqual(answers.host.columns, answers.tab.columns, name, file: file, line: line)
      XCTAssertEqual(answers.host.rows, answers.tab.rows, name, file: file, line: line)
    }
    let area = try pair.hostProbe.ask("\u{1b}[14t", typing: pair.host.type)
    XCTAssertEqual(
      area.reply, "\u{1b}[4;\(area.pixelHeight);\(area.pixelWidth)t\u{1b}[0n",
      "\(moment): PTY のピクセルの寸法", file: file, line: line)
  }
}

private struct JobSet {
  private static let names = ["foreground", "background", "nohup", "session"]
  private static let survivorCount = 3

  let command: String
  private let folder: URL

  init(named name: String) throws {
    folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let job = folder.appendingPathComponent("job.sh")
    try """
    cd "$(dirname "$0")"
    echo $$ > "$1.writing"
    mv "$1.writing" "$1.pid"
    while [ ! -e gate ] && [ -d '\(folder.path)' ]; do sleep 0.05; done
    : > "$1.survived"

    """.write(to: job, atomically: true, encoding: .utf8)
    let shell = folder.appendingPathComponent("shell.sh")
    try """
    set -m
    /bin/sh '\(job.path)' background &
    nohup /bin/sh '\(job.path)' nohup > /dev/null 2>&1 &
    /usr/bin/python3 -c 'import os, sys
    if os.fork() == 0:
        os.setsid()
        os.execv("/bin/sh", ["/bin/sh"] + sys.argv[1:])' '\(job.path)' session
    /bin/sh '\(job.path)' foreground

    """.write(to: shell, atomically: true, encoding: .utf8)
    command = "/bin/sh '\(shell.path)'"
  }

  func waitUntilStarted() throws {
    pumpMain(
      until: { Self.names.allSatisfy { exists("\($0).pid") } },
      timeout: ControlProcess.tabSettleTimeout, "\(folder.lastPathComponent) のジョブがそろう")
  }

  func survivors() throws -> [String] {
    let recorded = try String(
      contentsOf: folder.appendingPathComponent("foreground.pid"), encoding: .utf8)
    let foreground = try XCTUnwrap(pid_t(recorded.trimmingCharacters(in: .newlines)))
    pumpMain(until: { kill(foreground, 0) != 0 }, "フォアグラウンドのジョブが終わる")
    try Data().write(to: folder.appendingPathComponent("gate"))
    let survived = { Self.names.filter { exists("\($0).survived") }.sorted() }
    pumpMain(until: { survived().count >= Self.survivorCount }, "残ったジョブ: \(survived())")
    return survived()
  }

  private func exists(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
  }
}
