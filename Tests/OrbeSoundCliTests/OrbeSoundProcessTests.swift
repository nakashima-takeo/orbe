import OrbeTestSupport
import XCTest

@testable import OrbeSound
@testable import orbe_sound

final class OrbeSoundProcessTests: XCTestCase {

  private struct Output {
    let status: Int32
    let stdout: String
    let stderr: String
  }

  private func run(_ args: [String]) throws -> Output {
    let binary = Bundle(for: Self.self).bundleURL
      .deletingLastPathComponent().appendingPathComponent("orbe-sound")
    let process = Process()
    process.executableURL = binary
    process.arguments = args
    process.environment = ["TMPDIR": TestScratch.caseDir.path]
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    let stdoutData = out.fileHandleForReading.readDataToEndOfFile()
    let stderrData = err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Output(
      status: process.terminationStatus,
      stdout: String(bytes: stdoutData, encoding: .utf8) ?? "",
      stderr: String(bytes: stderrData, encoding: .utf8) ?? "")
  }

  private func tempPath(_ suffix: String) -> URL {
    TestScratch.caseDir
      .appendingPathComponent("orbe-sound-cli-test-\(UUID().uuidString)\(suffix)")
  }

  func testNoArgumentsPrintsUsageAndExitsTwo() throws {
    let result = try run([])
    XCTAssertEqual(result.status, 2)
    XCTAssertTrue(result.stdout.contains("USAGE:"))
  }

  func testHelpExitsZeroOnlyInTheCommandPosition() throws {
    let help = try run(["--help"])
    XCTAssertEqual(help.status, 0)
    XCTAssertTrue(help.stdout.contains("USAGE:"))
    XCTAssertEqual(try run(["list", "--help"]).status, 2)
  }

  func testUnknownCommandExitsTwo() throws {
    let result = try run(["frobnicate"])
    XCTAssertEqual(result.status, 2)
    XCTAssertTrue(result.stderr.contains("unknown command"))
  }

  func testListNamesEveryCatalogAndScratchSound() throws {
    let result = try run(["list"])
    XCTAssertEqual(result.status, 0)
    for family in NotificationSound.allCases {
      XCTAssertTrue(result.stdout.contains(family.rawValue), "\(family.rawValue) が載らない")
    }
    for entry in Scratch.entries {
      XCTAssertTrue(result.stdout.contains(entry.name), "\(entry.name) が載らない")
    }
  }

  func testRenderWritesAWavAndPrintsThePath() throws {
    let catalogOut = tempPath(".wav")
    let catalog = try run(["render", "glass", "done", "--rate", "8000", "--out", catalogOut.path])
    XCTAssertEqual(catalog.status, 0)
    XCTAssertTrue(catalog.stdout.contains(catalogOut.path))
    XCTAssertEqual(
      String(bytes: try Data(contentsOf: catalogOut).prefix(4), encoding: .utf8), "RIFF")

    guard let scratchName = Scratch.entries.first?.name else {
      throw XCTSkip("scratch が空")
    }
    let scratchOut = tempPath(".wav")
    let scratch = try run([
      "render", scratchName, "-", "--rate", "8000", "--out", scratchOut.path,
    ])
    XCTAssertEqual(scratch.status, 0, scratch.stderr)
    XCTAssertTrue(FileManager.default.fileExists(atPath: scratchOut.path))
  }

  func testRenderWithoutOutUsesATemporaryPathWithAFlattenedName() throws {
    let result = try run(["render", "glass", "done", "--rate", "8000"])
    XCTAssertEqual(result.status, 0, result.stderr)
    let path = String(result.stdout.split(separator: " ").last ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    defer { try? FileManager.default.removeItem(atPath: path) }
    XCTAssertEqual(
      URL(fileURLWithPath: path).standardizedFileURL.path,
      TestScratch.caseDir.appendingPathComponent("orbe-sound-glass-done.wav").standardizedFileURL
        .path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
  }

  func testAnalyzePrintsTheMetricsRow() throws {
    let result = try run(["analyze", "glass", "done", "--rate", "8000"])
    XCTAssertEqual(result.status, 0)
    for token in ["glass/done", "peak", "rms", "crest", "spectral peaks"] {
      XCTAssertTrue(result.stdout.contains(token), "\(token) が出ない: \(result.stdout)")
    }
  }

  func testAnalyzeAllListsEverySound() throws {
    let result = try run(["analyze", "--all", "--rate", "8000"])
    XCTAssertEqual(result.status, 0)
    let expected =
      NotificationSound.allCases.count * AgentSoundEvent.allCases.count + Scratch.entries.count
    XCTAssertEqual(result.stdout.split(separator: "\n").count, expected)
  }

  func testBoardParsesArgumentsAndPrintsTheIndexPath() throws {
    let dir = tempPath("")
    let result = try run(["board", "--out", dir.path, "--rate", "8000"])
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(
      result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("index.html"))
  }

  func testBoardWithoutOutUsesTMPDIR() throws {
    let result = try run(["board", "--rate", "8000"])
    XCTAssertEqual(result.status, 0, result.stderr)
    let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let expected = TestScratch.caseDir
      .appendingPathComponent("orbe-sound-board", isDirectory: true)
      .appendingPathComponent("index.html")
    XCTAssertEqual(
      URL(fileURLWithPath: path).standardizedFileURL.path,
      expected.standardizedFileURL.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
  }

  func testSoundResolutionErrorsExitTwo() throws {
    let unknown = try run(["render", "nosuch", "done"])
    XCTAssertEqual(unknown.status, 2)
    XCTAssertTrue(unknown.stderr.contains("unknown sound"))

    let catalogNeedsEvent = try run(["analyze", "glass", "-", "--rate", "8000"])
    XCTAssertEqual(catalogNeedsEvent.status, 2)
    XCTAssertTrue(catalogNeedsEvent.stderr.contains("needs <done|waiting>"))

    guard let scratchName = Scratch.entries.first?.name else { throw XCTSkip("scratch が空") }
    let scratchHasNoEvents = try run(["analyze", scratchName, "done"])
    XCTAssertEqual(scratchHasNoEvents.status, 2)
    XCTAssertTrue(scratchHasNoEvents.stderr.contains("has no events"))
  }

  func testLeftoverTokensAreRejected() throws {
    for args in [
      ["render", "glass", "done", "extra"],
      ["play", "glass", "done", "extra"],
      ["list", "--verbose"],
      ["analyze", "glass", "done", "--nope", "1"],
      ["board", "extra"],
    ] {
      let result = try run(args)
      XCTAssertEqual(result.status, 2, "\(args)")
      XCTAssertTrue(
        result.stderr.contains("unknown option") || result.stderr.contains("unexpected argument"),
        "\(args): \(result.stderr)")
    }
  }

  func testInvalidRateAndVolumeAreUsageErrorsOnEveryPath() throws {
    for args in [
      ["analyze", "glass", "done", "--rate", "4000"],
      ["analyze", "--all", "--rate", "abc"],
      ["board", "--rate", "inf"],
      ["render", "glass", "done", "--rate", "1e300"],
      ["render", "glass", "done", "--volume", "101"],
    ] {
      let result = try run(args)
      XCTAssertEqual(result.status, 2, "\(args)")
      XCTAssertTrue(result.stderr.contains("invalid"), "\(args): \(result.stderr)")
    }
  }

  func testEmptyOptionValuesAreUsageErrors() throws {
    for args in [
      ["board", "--out", ""],
      ["render", "glass", "done", "--out", "   "],
    ] {
      let result = try run(args)
      XCTAssertEqual(result.status, 2, "\(args)")
      XCTAssertTrue(result.stderr.contains("--out requires"), "\(args): \(result.stderr)")
    }
  }

  func testUnwritableOutputPathExitsOne() throws {
    let result = try run([
      "render", "glass", "done", "--rate", "8000",
      "--out", "/nonexistent-dir-orbe-sound-test/x.wav",
    ])
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.stderr.contains("cannot write"))
  }
}
