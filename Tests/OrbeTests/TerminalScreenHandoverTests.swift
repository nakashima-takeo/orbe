import Foundation
import GhosttyVt
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class TerminalScreenHandoverTests: OrbeTestCase {
  private final class RecordedScreen {
    let screen: TerminalScreen
    private(set) var folders: [String] = []
    private var replies: [UInt8] = []

    init(_ screen: TerminalScreen) {
      self.screen = screen
      screen.onEvent = { [unowned self] event in
        switch event {
        case .reply(let bytes): replies += bytes
        case .workingDirectory(let folder): folders.append(folder)
        case .title, .synchronizedOutput, .programStatus, .commandEnd: break
        }
      }
    }

    func answers(to output: String) -> String {
      replies = []
      process(Array(output.utf8))
      return String(bytes: replies, encoding: .utf8) ?? ""
    }

    func process(_ output: [UInt8]) { output.withUnsafeBytes(screen.process) }
  }

  private static let questions = [
    "\u{1b}]10;?\u{7}\u{1b}]11;?\u{7}\u{1b}]12;?\u{7}\u{1b}]4;1;?\u{7}\u{1b}]4;2;?\u{7}",
    "\u{1b}P$q q\u{1b}\\\u{1b}[?12$p", "\u{1b}[1;1;1;1;1;2*y", "\u{1b}[?2027$p",
    "\u{1b}[>q\u{1b}[c\u{1b}[18t",
  ].joined()
  private static let changes =
    "\u{1b}]10;#010203\u{7}\u{1b}]11;#040506\u{7}\u{1b}]12;#070809\u{7}\u{1b}]4;1;#0a0b0c\u{7}"
    + "\u{1b}[1mA"
  private static let steadyBar = "\u{1b}[6 q"
  private static let blinkingBar = "\u{1b}[5 q"

  func testAProgramGetsTheSameAnswersFromARestoredScreen() throws {
    let outputs = [
      "何も変えない": "", "色と、点滅するバーのカーソル": Self.changes + Self.blinkingBar,
      "色と、点滅しないバーのカーソル": Self.changes + Self.steadyBar,
    ]
    let folder = "/usr/作業 100%"
    for blink in TerminalSettings.CursorBlink.allCases {
      let settings = settings(blink)
      var later = settings
      later.foreground = .init(red: 0x11, green: 0x12, blue: 0x13)
      later.cursorStyle = .block
      for (name, output) in outputs {
        let original = try screen(settings, in: folder)
        original.process(Array(output.utf8))
        let sequences = try XCTUnwrap(original.screen.encoded(as: .vt))
        let shown = try screen(settings, in: nil)
        shown.process(sequences)
        let restored = [
          "画面のコピー": try handOver(original.screen, as: .snapshot),
          "VT 形式": try handOver(original.screen, as: .vt), "画面側の VT 形式": shown,
        ]

        let answers = original.answers(to: Self.questions)
        original.screen.apply(later)
        let laterAnswers = original.answers(to: Self.questions)

        XCTAssertEqual(shown.folders, [folder])
        for (form, screen) in restored {
          let name = "\(form)、\(name)、点滅の設定 \(blink)"
          XCTAssertEqual(screen.answers(to: Self.questions), answers, name)
          screen.screen.apply(later)
          XCTAssertEqual(
            screen.answers(to: Self.questions), laterAnswers, "\(name): 設定を変えた後")
        }
      }
    }
  }

  func testASequenceCutOffByTheVTFormIsNotRun() throws {
    let original = try screen(settings(.unset), in: "/usr/sent")
    let shown = try screen(settings(.unset), in: nil)
    shown.process(Array("\u{1b}]7;file://localhost/usr/unfinished".utf8))

    shown.process(try XCTUnwrap(original.screen.encoded(as: .vt)))

    XCTAssertEqual(shown.folders, ["/usr/sent"])
  }

  func testAScreenWithoutContentKeepsOnlyTheStateThatProgramsDependOn() throws {
    let lines = (1...50).map { "line \($0)\r\n" }.joined()
    let prompt = "\u{1b}]133;A\u{7}$ "
    let scrollingRegion = "\u{1b}[5;10r"
    let onlyTabStopAtColumn21 = "\u{1b}[3g\u{1b}[1;21H\u{1b}H"
    let state = scrollingRegion + onlyTabStopAtColumn21 + "\u{1b}[7H"
    let questions = "\u{1b}[?1049$p\u{1b}P$qr\u{1b}\\\u{1b}[6n\r\t\u{1b}[6n"
    let answers = "\u{1b}P1$r5;10r\u{1b}\\\u{1b}[7;3R\u{1b}[7;21R"
    for (name, output, modeAnswer, returnToMain) in [
      ("主画面", lines + state + prompt, "\u{1b}[?1049;2$y", ""),
      (
        "代替画面", lines + prompt + "\u{1b}[?1049h" + state + "$ ", "\u{1b}[?1049;1$y",
        "\u{1b}[?1049l"
      ),
    ] {
      let original = try screen(settings(.unset), in: nil)
      original.process(Array(output.utf8))

      let emptied = RecordedScreen(
        try XCTUnwrap(
          original.screen.withoutContent(shownTitle: nil, workingDirectory: "/usr"), name))

      XCTAssertEqual(emptied.screen.text(scrollback: true), "", name)
      XCTAssertEqual(emptied.answers(to: questions), modeAnswer + answers, name)
      for screen in [original, emptied] { screen.process(Array(returnToMain.utf8)) }
      XCTAssertEqual(emptied.screen.text(scrollback: true), "", "\(name): 主画面")
      XCTAssertTrue(original.screen.isAtPrompt, "\(name): 前提")
      XCTAssertFalse(emptied.screen.isAtPrompt, name)
    }
  }

  func testAProgramContinuesWhereItLeftOffOnAScreenRestoredFromTheVTForm() throws {
    let wrapped = String(repeating: "a", count: 100)
    let outputs = [
      "最後に指定したマウスの方式と形式": "\u{1b}[?1003h\u{1b}[?1000h\u{1b}[?1006h\u{1b}[?1015h",
      "折り返した先の行頭の消去": "\(wrapped)\u{1b}[2;1H\u{1b}[5X\u{1b}[5;1H",
      "右端まで埋めた行の、折り返した先が空": "\(wrapped.prefix(80)) \r\u{1b}[K",
      "原点モードで、範囲の外にあるカーソル":
        "\u{1b}[20;1Hbottom\u{1b}[?6h\u{1b}[20;80Hx\u{1b}7\u{1b}[5;10r\u{1b}8",
      "入ったときと違うモードで、代替画面から戻る": "main\u{1b}[?1049halternate\u{1b}[?47l",
    ]
    for (name, output) in outputs {
      let original = try screen(settings(.unset), in: nil)
      original.process(Array(output.utf8))
      let restored = try handOver(original.screen, as: .vt)

      XCTAssertEqual(mouseReport(on: restored.screen), mouseReport(on: original.screen), name)
      let screens = [original, restored].map { screen in
        let position = screen.answers(to: "\u{1b}[6n")
        screen.process(Array("next\u{1b}[?1049h".utf8))
        let alternate = screen.screen.text(scrollback: true)
        screen.process(Array("\u{1b}[?1049l".utf8))
        return [position, alternate, screen.screen.text(scrollback: true)]
      }

      XCTAssertEqual(screens[1], screens[0], name)
    }
  }

  func testImagesLargerThanTheDefaultLimitAreHandedOver() throws {
    let side = 2000
    let image = TestScratch.caseDir.appendingPathComponent("image")
    try Data(count: side * side * 3).write(to: image)
    let path = Data(image.path.utf8).base64EncodedString()
    let original = try screen(settings(.unset), in: nil)
    let accepted = "\u{1b}_Gi=1;OK\u{1b}\\"
    XCTAssertEqual(
      original.answers(to: "\u{1b}_Ga=t,f=24,s=\(side),v=\(side),i=1,t=f;\(path)\u{1b}\\"), accepted
    )

    let restored = try handOver(original.screen, as: .snapshot)

    XCTAssertEqual(restored.answers(to: "\u{1b}_Ga=p,i=1\u{1b}\\"), accepted)
  }

  func testAnImageFileIsReadOnlyByTheHostEvenIfTheScreenConnectsDuringTheCommand() throws {
    var settings = settings(.unset)
    settings.imageTemporaryDirectory = TestScratch.caseDir.path
    let image = TestScratch.caseDir.appendingPathComponent("tty-graphics-protocol-image")
    let path = Data(image.path.utf8).base64EncodedString()
    let control = "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,t=t"
    let command = "\(control);\(path)\u{1b}\\"
    let beginnings = [
      "コマンドの前": "", "指定の途中": String(control.dropLast(4)), "パスの途中": "\(control);\(path.prefix(8))",
    ]
    for (name, beginning) in beginnings {
      for encoding in [ScreenEncoding.snapshot, .vt] {
        let name = "\(name)につながる、\(encoding)"
        try Data(count: 3).write(to: image)
        let host = try screen(settings, in: nil)
        host.process(Array(beginning.utf8))
        let shown = try handOver(host.screen, as: encoding)
        var sent: [UInt8] = []
        host.screen.onOutput = { sent += $0 }
        host.process(Array(command.utf8.dropFirst(beginning.utf8.count)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path), "前提: 読んだ側がファイルを消す")
        try Data(count: 3).write(to: image)

        shown.process(sent)

        XCTAssertTrue(
          FileManager.default.fileExists(atPath: image.path), "\(name): 画面側が、作り直されたファイルを消した")
        XCTAssertEqual(
          shown.answers(to: "\u{1b}_Ga=p,i=1\u{1b}\\"), "\u{1b}_Gi=1;OK\u{1b}\\", name)
      }
    }
  }

  func testAShellContinuesEvenIfItsScreenCannotBeRead() throws {
    for screen in [TerminalHandover.Screen.unreadable, .copied(.snapshot, Data("broken".utf8))] {
      let shell = try resume(try launch(.echo), showing: screen)

      shell.type("typed\n")

      shell.waitForText("got typed")
    }
  }

  func testAShellStoppedOrEndedBeforeTheHandoverIsReportedAsEnded() throws {
    var stopping = try launch(.sh("read line"))
    stopping.isStopping = true
    let ended = try launch(.sh("exit 7"))
    pumpMain(until: { hasEnded(ended) }, "前提: 引き継ぐ前に終わる")

    for (shell, status) in [(stopping, ShellExit.Status.signal(SIGHUP)), (ended, .code(7))] {
      let resumed = try resume(shell, showing: nil)

      resumed.waitForExit()

      XCTAssertEqual(resumed.exits.map(\.status), [status])
    }
  }

  func testAClearFromAnotherShellIsLeftOutOnlyWhereTheShellIsKnown() throws {
    let clear = Data(#"{"terminal":1,"shellId":"other","state":"clear"}"#.utf8)
    let header = try XCTUnwrap(AgentHookReport.header(in: clear))
    for (id, expected) in [("shell-1", 0), (nil, 1)] {
      let launched = try launch(.echo)
      let shell = RunningShell(
        id: id, pty: launched.pty, pid: launched.pid, startedAt: launched.startedAt, unwritten: [])
      let resumed = try resume(shell, showing: nil)

      resumed.terminal.addReport(clear, header) {}

      let suspended = try XCTUnwrap(resumed.terminal.suspend(until: .now() + 20))
      defer { suspended.resume() }
      let kept = try XCTUnwrap(suspended.handover(TerminalID(1), as: nil))
      XCTAssertEqual(kept.reports.count, expected, "引き継いだ識別子: \(id ?? "無し")")
      XCTAssertEqual(kept.shell.id, id, "次の引き継ぎに書く識別子")
    }
  }

  private func launch(_ launch: ShellLaunch) throws -> RunningShell {
    try RunningShell.launch(launch, size: HostedShell.size)
  }

  private func hasEnded(_ shell: RunningShell) -> Bool {
    var info = siginfo_t()
    return waitid(P_PID, id_t(shell.pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0
      && info.si_pid == shell.pid
  }

  private func resume(
    _ shell: RunningShell, showing copy: TerminalHandover.Screen?
  ) throws -> HostedShell {
    let handover = handover(of: try screen(settings(.unset), in: nil).screen, as: copy, to: shell)
    return try host { onEvent in try HostedTerminal.resume(handover, onEvent: onEvent) }
  }

  private func settings(_ blink: TerminalSettings.CursorBlink) -> TerminalSettings {
    var settings = TerminalSettings.fallback
    settings.cursorStyle = .underline
    settings.cursorBlink = blink
    settings.reportsChecksum = true
    settings.checksumExtension = 1
    settings.ghosttyVersion = "1.4.0"
    return settings
  }

  private func screen(
    _ settings: TerminalSettings, in folder: String?
  ) throws -> RecordedScreen {
    let launchSettings = TerminalLaunchSettings(
      scrollbackByteLimit: nil, scrollbackLineLimit: nil, graphemeWidth: .legacy)
    return RecordedScreen(
      try TerminalScreen(
        size: TerminalSize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16),
        launchSettings: launchSettings, settings: settings, workingDirectory: folder))
  }

  private func mouseReport(on screen: TerminalScreen) -> String {
    var encoder: GhosttyMouseEncoder?
    var event: GhosttyMouseEvent?
    ghostty_mouse_encoder_new(nil, &encoder)
    ghostty_mouse_event_new(nil, &event)
    defer {
      ghostty_mouse_encoder_free(encoder)
      ghostty_mouse_event_free(event)
    }
    var size = GhosttyMouseEncoderSize()
    size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
    (size.screen_width, size.screen_height) = (640, 384)
    (size.cell_width, size.cell_height) = (8, 16)
    ghostty_mouse_encoder_setopt(encoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
    ghostty_mouse_encoder_setopt_from_terminal(encoder, screen.terminal)
    ghostty_mouse_event_set_position(event, GhosttyMousePosition(x: 100, y: 100))
    return [GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_ACTION_MOTION].map { action in
      ghostty_mouse_event_set_action(event, action)
      if action == GHOSTTY_MOUSE_ACTION_PRESS {
        ghostty_mouse_event_set_button(event, GHOSTTY_MOUSE_BUTTON_LEFT)
      } else {
        ghostty_mouse_event_clear_button(event)
      }
      var bytes = [CChar](repeating: 0, count: 64)
      var count = 0
      ghostty_mouse_encoder_encode(encoder, event, &bytes, bytes.count, &count)
      return String(cString: bytes)
    }.joined(separator: " ")
  }

  private func handOver(
    _ screen: TerminalScreen, as encoding: ScreenEncoding
  ) throws -> RecordedScreen {
    let bytes = try XCTUnwrap(screen.encoded(as: encoding))
    let terminal = handover(
      of: screen, as: .copied(encoding, Data(bytes)),
      to: RunningShell(id: nil, pty: -1, pid: -1, startedAt: .now(), unwritten: []))
    let file = try Handover(
      lock: -1, listener: -1, connection: nil, openFileLimit: nil, terminals: [terminal]
    ).write()
    let received = try XCTUnwrap(Handover(readingFrom: file)?.terminals.first)
    return RecordedScreen(try TerminalScreen(restoring: received))
  }

  private func handover(
    of screen: TerminalScreen, as copy: TerminalHandover.Screen?, to shell: RunningShell
  ) -> TerminalHandover {
    TerminalHandover(
      id: TerminalID(1), shell: shell, size: screen.size, launchSettings: screen.launchSettings,
      settings: screen.settings, title: nil, isTitleSetByProgram: false, workingDirectory: "/usr",
      reports: [], hasStatusToClear: false, screen: copy)
  }
}
