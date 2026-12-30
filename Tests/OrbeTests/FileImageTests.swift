import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

final class FileImageTests: OrbeTestCase {
  private static let instruction = "Ga=t,f=24,s=1,v=1,i=1,t="
  private static let end = "\u{1b}\\"
  private static let pixel = Data([1, 2, 3])

  func testEveryFormThatGhosttyExecutesReachesTheScreenWithItsContents() throws {
    let path = try file(holding: Self.pixel)
    let start = "\(Self.instruction)f;"
    let forms: [(name: String, bytes: [UInt8])] = [
      ("APC", Array("\u{1b}_\(start)\(path)".utf8)),
      ("SOS", Array("\u{1b}X\(start)\(path)".utf8)),
      ("PM", Array("\u{1b}^\(start)\(path)".utf8)),
      ("名前の前の 0xA0", Array("\u{1b}_".utf8) + [0xA0] + Array("\(start)\(path)".utf8)),
      ("場所の前の 0x9F", Array("\u{1b}_\(start)".utf8) + [0x9F] + Array(path.utf8)),
    ]
    for (name, bytes) in forms {
      let screen = try SentScreen()

      screen.process(bytes + Array(Self.end.utf8))

      let contents = "t=d,m=0;\(Self.pixel.base64EncodedString())\(Self.end)"
      XCTAssertTrue(screen.sent.hasSuffix(contents), "\(name): \(screen.sent.debugDescription)")
    }
  }

  func testTheContentsAreReadBeforeTheProgramIsToldThatItsImageWasAccepted() throws {
    let path = try file(holding: Self.pixel)
    let location = TestScratch.caseDir.appendingPathComponent("image").path
    let screen = try SentScreen()
    var replies = 0
    // プログラムは、受け付けたという答えを受け取ると、ファイルを書き換えてよい。
    screen.screen.onEvent = { event in
      guard case .reply = event else { return }
      replies += 1
      XCTAssertEqual(truncate(location, 0), 0)
    }

    screen.process(Array("\u{1b}_\(Self.instruction)f;\(path)\(Self.end)".utf8))

    XCTAssertEqual(replies, 1)
    XCTAssertTrue(
      screen.sent.hasSuffix("m=0;\(Self.pixel.base64EncodedString())\(Self.end)"),
      screen.sent.debugDescription)
  }

  func testAnInstructionContinuesAfterAResetInTheMiddle() throws {
    let path = try file(holding: Self.pixel)
    for (name, start, rest) in [
      ("種類の指定の途中", Self.instruction, "f;\(path)"),
      ("場所の途中", "\(Self.instruction)f;\(path.prefix(4))", String(path.dropFirst(4))),
    ] {
      let screen = try SentScreen()
      screen.process(Array("\u{1b}_\(start)".utf8))

      screen.screen.reset()
      screen.process(Array("\(rest)\(Self.end)".utf8))

      let contents = "t=d,m=0;\(Self.pixel.base64EncodedString())\(Self.end)"
      XCTAssertTrue(screen.sent.hasSuffix(contents), "\(name): \(screen.sent.debugDescription)")
    }
  }

  func testAFileThatOutgrowsTheLimitAfterItWasAcceptedIsNotRead() throws {
    let path = try file(holding: Self.pixel)
    let image = try XCTUnwrap(
      FileImage(sequence: Array("\u{1b}_\(Self.instruction)f;\(path)".utf8)))
    let file = try XCTUnwrap(image.open())
    var sent = 0
    image.sendContents(of: file) { sent += $0.count }
    XCTAssertGreaterThan(sent, 0, "前提: 伸びる前は読める")

    let ghosttyLimit: off_t = 400 * 1024 * 1024
    let location = TestScratch.caseDir.appendingPathComponent("image").path
    XCTAssertEqual(truncate(location, ghosttyLimit + 1), 0)
    sent = 0
    image.sendContents(of: file) { sent += $0.count }

    XCTAssertEqual(sent, 0)
  }

  func testAnImageWhoseSizeOverflowsIsNotRead() throws {
    _ = try file(holding: Self.pixel)
    let file = try FileHandle(
      forReadingFrom: TestScratch.caseDir.appendingPathComponent("image"))
    for (side, expected) in [(UInt32(0), 0), (1, 1), (.max, 0)] {
      let image = try XCTUnwrap(
        FileImage(sequence: Array("\u{1b}_Ga=t,f=24,s=\(side),v=\(side),i=1,t=s;AAAA".utf8)))
      var sent = ""
      image.sendContents(of: file) { sent += String(bytes: $0, encoding: .isoLatin1) ?? "" }

      XCTAssertEqual(
        sent.components(separatedBy: Self.pixel.base64EncodedString()).count - 1, expected,
        "\(side) 画素四方")
    }
  }

  func testANamedPipeIsPassedOnAsUnreadableWithoutWaitingForItsWriter() throws {
    let pipe = TestScratch.caseDir.appendingPathComponent("tty-graphics-protocol-pipe")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
    let path = Data(pipe.path.utf8).base64EncodedString()
    let screen = try SentScreen()
    var settings = TerminalSettings.fallback
    settings.imageTemporaryDirectory = TestScratch.caseDir.path
    screen.screen.apply(settings)
    for hasWriter in [false, true] {
      let writer = hasWriter ? open(pipe.path, O_RDWR | O_CLOEXEC) : -1
      defer { if hasWriter { close(writer) } }
      for medium in ["f", "t"] {
        let instruction = "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,t=\(medium);\(path)\(Self.end)"
        let processed = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
          screen.process(Array(instruction.utf8))
          processed.signal()
        }

        let name = "t=\(medium)、書き手がいる: \(hasWriter)"
        guard processed.wait(timeout: .now() + 20) == .success else {
          return XCTFail("\(name): 端末が止まった")
        }
        XCTAssertFalse(screen.sent.contains("t=d"), name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pipe.path), name)
      }
    }
  }

  private func file(holding contents: Data) throws -> String {
    let file = TestScratch.caseDir.appendingPathComponent("image")
    try contents.write(to: file)
    return Data(file.path.utf8).base64EncodedString()
  }
}

private final class SentScreen {
  let screen: TerminalScreen
  private var bytes: [UInt8] = []

  init() throws {
    screen = try TerminalScreen(
      size: TerminalSize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16),
      launchSettings: .fallback, settings: .fallback, workingDirectory: nil)
    screen.onOutput = { [unowned self] in bytes += $0 }
  }

  var sent: String { String(bytes: bytes, encoding: .isoLatin1) ?? "" }

  func process(_ output: [UInt8]) { output.withUnsafeBytes(screen.process) }
}
