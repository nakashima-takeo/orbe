import Foundation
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
        case .title, .synchronizedOutput: break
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

  private func handOver(
    _ screen: TerminalScreen, as encoding: ScreenEncoding
  ) throws -> RecordedScreen {
    let bytes = try XCTUnwrap(screen.encoded(as: encoding))
    let terminal = TerminalHandover(
      id: TerminalID(1),
      shell: RunningShell(pty: -1, pid: -1, startedAt: .now(), unwritten: []), size: screen.size,
      launchSettings: screen.launchSettings, settings: screen.settings, title: nil,
      isTitleSetByProgram: false, workingDirectory: "/usr",
      screen: .copied(encoding, Data(bytes)))
    let file = try Handover(
      lock: -1, listener: -1, connection: nil, openFileLimit: nil, terminals: [terminal]
    ).write()
    let received = try XCTUnwrap(Handover(readingFrom: file)?.terminals.first)
    return RecordedScreen(try TerminalScreen(restoring: received))
  }
}
