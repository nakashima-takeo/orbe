import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class TerminalPerfTests: OrbeTestCase {
  private typealias Failure = TerminalHostLink.ConnectFailure

  private struct Speed {
    let typing: Double
    let output: Double
  }

  private static let rounds = 12
  private static let keystrokes = 36
  private static let loadLimit = 8.0
  /// 負荷の低い Mac で測った、ghostty が自分でシェルを起動する端末の値（ミリ秒・秒）
  private static let quietMac = Speed(typing: 0.53, output: 0.26)
  private static let quietMacTolerance = 1.5
  private static let typingDelayLimit = 1.0
  private static let outputTimeLimit = 1.0
  private static let memoryLimit = 60.0

  /// 測定そのものが負荷を上げるので、最初のテストの前に 1 度だけ読む。
  private static let loadBeforeTests: Double = {
    var averages = [Double](repeating: 0, count: 1)
    return getloadavg(&averages, 1) == 1 ? averages[0] : 0
  }()

  override func setUpWithError() throws {
    try super.setUpWithError()
    continueAfterFailure = false
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_TERMINAL_PERF"] == "1", "ORBE_TERMINAL_PERF=1 で走る")
    try XCTSkipIf(
      Self.loadBeforeTests > Self.loadLimit,
      "直前の 1 分の負荷平均が \(Int(Self.loadBeforeTests.rounded(.up))) で、\(Int(Self.loadLimit)) を超えているため、測定しない"
    )
  }

  func testTypingAndOutputSpeed() throws {
    let command = try shellCommand()
    let (terminals, _) = try connectToHost()
    var direct: [Speed] = []
    var hosted: [Speed] = []

    for round in 1...Self.rounds {
      let shell = try GhosttyShell(command, in: "/usr")
      direct.append(try speed(of: XCTUnwrap(shell.surface)))
      shell.close()
      let terminal = terminals.makeTerminal(for: round)
      hosted.append(try speed(of: open(terminal, shell.launch)))
      terminal.close()
    }

    reportPerf("direct", "typing-ms", direct.map(\.typing), digits: 2)
    reportPerf("host", "typing-ms", hosted.map(\.typing), digits: 2)
    reportPerf("direct", "output-40MB-s", direct.map(\.output), digits: 2)
    reportPerf("host", "output-40MB-s", hosted.map(\.output), digits: 2)
    let directTyping = perfMedian(direct.map(\.typing))
    try XCTSkipIf(
      directTyping > Self.quietMac.typing * Self.quietMacTolerance
        || perfMedian(direct.map(\.output)) > Self.quietMac.output * Self.quietMacTolerance,
      "direct が、負荷の低い Mac での値の \(Self.quietMacTolerance) 倍を超えたため、結果を使わない")
    XCTAssertLessThanOrEqual(
      perfMedian(hosted.map(\.typing)) - directTyping, Self.typingDelayLimit)
    XCTAssertLessThanOrEqual(perfMedian(hosted.map(\.output)), Self.outputTimeLimit)
  }

  func testHostMemoryForOneFullHistory() throws {
    let (terminals, host) = try connectToHost()
    let terminal = terminals.makeTerminal(for: 1)
    let launch = TerminalLaunch(cwd: "/usr", command: try shellCommand())
    let surface = try open(terminal, launch)
    waitForText("READY", on: surface)
    let afterOpening = try footprint(of: host.id)

    _ = try outputTime(on: surface)
    RunLoop.main.run(until: Date().addingTimeInterval(5))
    let added = try footprint(of: host.id) - afterOpening

    reportPerf("host", "memory-MB", [added])
    XCTAssertLessThanOrEqual(added, Self.memoryLimit)
    terminal.close()
  }

  func testTimeToShowATerminalForTheFirstTime() throws {
    let (terminals, _) = try connectToHost()
    var id = 0
    for megabytes in [0, 1, 40] {
      let output = try caseFile(
        "history-\(megabytes).txt", String(repeating: Self.outputPart(), count: megabytes))
      let script = try caseFile(
        "history-\(megabytes).sh", "cat '\(output.path)'; echo READY; exec cat > /dev/null\n")
      let launch = TerminalLaunch(cwd: "/usr", command: "/bin/sh '\(script.path)'")
      var times: [Double] = []
      for _ in 1...Self.rounds {
        id += 1
        let terminal = terminals.makeTerminal(for: id)
        terminal.start(launch)
        waitForText("READY", in: terminal)

        let began = CACurrentMediaTime()
        let surface = try show(terminal)
        while !screen(of: surface).contains("READY") {
          guard CACurrentMediaTime() - began < 5 else {
            XCTFail("端末の中身が画面に現れない")
            break
          }
          RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
        times.append((CACurrentMediaTime() - began) * 1000)
        terminal.close()
      }
      reportPerf("host", "first-show-\(megabytes)MB-ms", times, digits: 1)
    }
  }

  private func shellCommand() throws -> String {
    let output = try caseFile("output.txt", String(repeating: Self.outputPart(), count: 40))
    let script = try caseFile(
      "shell.sh", "echo READY; cat > /dev/null; cat '\(output.path)'; echo FINISHED; exec cat\n")
    return "/bin/sh '\(script.path)'"
  }

  private static func outputPart() -> String {
    let words = [
      "brown", "build", "dog", "error", "Features", "fox", "jumps", "lazy", "Orbe", "over",
      "quick", "Sources", "swift", "the", "warning", "テスト", "完了", "警告",
    ]
    var part = ""
    var line = 0
    while part.utf8.count < 1 << 20 {
      line += 1
      let text = (0...line % 14).map { words[(line * 31 + $0 * 17) % words.count] }
      part += "\u{1b}[3\(line % 8)m\(1_000_000 + line)\u{1b}[0m \(text.joined(separator: " "))\n"
    }
    return part
  }

  private func connectToHost() throws -> (terminals: HostTerminals, host: HostProcess) {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    var host: HostProcess?
    let link = TerminalHostLink(paths) { arguments throws(Failure) in
      do {
        let started = try self.startHostProcess(arguments)
        host = started
        return started.id
      } catch {
        throw .launchRejected(reason: "\(error)")
      }
    }
    let terminals = HostTerminals(paths, link: link)
    terminals.start()
    pumpMain(
      until: { terminals.hostState == .connected }, timeout: HostProcess.timeout, "端末ホストにつながる")
    return (terminals, try XCTUnwrap(host))
  }

  private func open(
    _ terminal: any TabTerminal, _ launch: TerminalLaunch
  ) throws -> ghostty_surface_t {
    terminal.start(launch)
    return try show(terminal)
  }

  private func show(_ terminal: any TabTerminal) throws -> ghostty_surface_t {
    let view = SurfaceView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600), terminal: terminal)
    let surface = try XCTUnwrap(terminal.makeSurface(in: view))
    surface.setVisible(true)
    let ptr = try XCTUnwrap(surface.ptr)
    ghostty_surface_set_content_scale(ptr, 2, 2)
    ghostty_surface_set_size(ptr, 1600, 1200)
    return ptr
  }

  private func speed(of surface: ghostty_surface_t) throws -> Speed {
    waitForText("READY", on: surface)
    let typing = typingTimes(on: surface)
    return Speed(typing: perfMedian(typing), output: try outputTime(on: surface))
  }

  private func typingTimes(on surface: ghostty_surface_t) -> [Double] {
    let letters = "abcdefghijklmnopqrstuvwxyz0123456789"
    XCTAssertEqual(letters.count, Self.keystrokes)
    return letters.indices.map { index in
      RunLoop.main.run(until: Date().addingTimeInterval(0.008))
      let began = CACurrentMediaTime()
      press(.committedText(String(letters[index])), on: surface)
      while !screen(of: surface).contains(letters[...index]) {
        guard CACurrentMediaTime() - began < 5 else {
          XCTFail("打った文字が画面に現れない: \(screen(of: surface))")
          break
        }
      }
      return (CACurrentMediaTime() - began) * 1000
    }
  }

  private func outputTime(on surface: ghostty_surface_t) throws -> Double {
    let enter = SurfaceKeyInput(
      keycode: UInt32(kVK_Return), text: nil, unshiftedCodepoint: 0, mods: GHOSTTY_MODS_NONE,
      consumedMods: GHOSTTY_MODS_NONE)
    let endOfInput = SurfaceKeyInput(
      keycode: SurfaceKeyInput.noKeycode, text: "d", unshiftedCodepoint: 0x64,
      mods: GHOSTTY_MODS_CTRL, consumedMods: GHOSTTY_MODS_NONE)
    press(enter, on: surface)
    let began = CACurrentMediaTime()
    press(endOfInput, on: surface)
    waitForText("FINISHED", on: surface)
    return CACurrentMediaTime() - began
  }

  private func press(_ input: SurfaceKeyInput, on surface: ghostty_surface_t) {
    var key = ghostty_input_key_s()
    key.action = GHOSTTY_ACTION_PRESS
    key.mods = input.mods
    key.keycode = input.keycode
    key.unshifted_codepoint = input.unshiftedCodepoint
    (input.text ?? "").withCString {
      if input.text != nil { key.text = $0 }
      _ = ghostty_surface_key(surface, key)
    }
  }

  private func screen(of surface: ghostty_surface_t) -> String {
    ghosttyText(of: surface, in: GHOSTTY_POINT_VIEWPORT) ?? ""
  }

  private func waitForText(_ expected: String, on surface: ghostty_surface_t) {
    pumpMain(
      until: { screen(of: surface).contains(expected) }, timeout: HostProcess.timeout,
      "画面: \(screen(of: surface))")
  }

  private func waitForText(_ expected: String, in terminal: any TabTerminal) {
    var text: String?
    var isReading = false
    pumpMain(
      until: {
        if !isReading {
          isReading = true
          terminal.readText(scrollback: false) { (text, isReading) = ($0, false) }
        }
        return text?.contains(expected) == true
      }, timeout: HostProcess.timeout, "画面: \(text ?? "")")
  }

  private func footprint(of process: pid_t) throws -> Double {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(process, RUSAGE_INFO_V4, $0)
      }
    }
    XCTAssertEqual(result, 0, "端末ホストのメモリを読めない")
    return Double(usage.ri_phys_footprint) / 1_048_576
  }
}
