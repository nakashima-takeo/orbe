import XCTest

@testable import OrbeSound

final class SoundImportTests: XCTestCase {
  private let sampleRate = 48000.0

  private func sine(seconds: Double, frequency: Double = 440, amplitude: Float = 0.3) -> [Float] {
    let count = Int(seconds * sampleRate)
    return (0..<count).map {
      amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate))
    }
  }

  private func loudness(_ processed: SoundImport.Processed) -> Double {
    SoundAnalysis.maxShortTermRMSDB(
      SoundRenderer.finalize(
        processed.samples, volume: SoundRenderer.defaultVolume, sampleRate: sampleRate),
      sampleRate: sampleRate)
  }

  func testTruncatesToTheMaximumDuration() throws {
    let processed = try SoundImport.process(
      sine(seconds: SoundImport.maxDuration + 1), sampleRate: sampleRate)
    XCTAssertEqual(processed.duration, SoundImport.maxDuration, accuracy: 1e-9)
    XCTAssertEqual(processed.samples.count, Int(SoundImport.maxDuration * sampleRate))
  }

  func testTruncationFadesTheTailButShortInputDoesNot() throws {
    func tailRMS(_ samples: [Float], from: Double, to: Double) -> Double {
      let range = Int(from * sampleRate)..<min(samples.count, Int(to * sampleRate))
      return SoundAnalysis.rmsDB(Array(samples[range]))
    }
    let truncated = try SoundImport.process(
      sine(seconds: SoundImport.maxDuration + 1), sampleRate: sampleRate)
    XCTAssertLessThan(
      tailRMS(truncated.samples, from: 9.9, to: 10.0),
      tailRMS(truncated.samples, from: 9.7, to: 9.8) - 5, "打ち切り末尾がフェードしていない")

    let intact = try SoundImport.process(sine(seconds: 2), sampleRate: sampleRate)
    XCTAssertEqual(
      tailRMS(intact.samples, from: 1.9, to: 2.0), tailRMS(intact.samples, from: 1.7, to: 1.8),
      accuracy: 1.0, "切っていない音の末尾は落とさない")
  }

  func testDeclicksBothEnds() throws {
    let count = Int(1.0 * sampleRate)
    let abrupt = (0..<count).map {
      Float(0.3 * cos(2 * Double.pi * 440 * Double($0) / sampleRate))
    }
    let processed = try SoundImport.process(abrupt, sampleRate: sampleRate)
    XCTAssertEqual(processed.samples.first ?? 1, 0, accuracy: 1e-6)
    XCTAssertEqual(processed.samples.last ?? 1, 0, accuracy: 1e-6)
    XCTAssertGreaterThan(processed.samples.map(abs).max() ?? 0, 0.01)
  }

  func testNormalizesLoudAndQuietInputToTheCatalogTarget() throws {
    for amplitude: Float in [0.9, 0.3, 0.01, 0.001] {
      let processed = try SoundImport.process(
        sine(seconds: 2, amplitude: amplitude), sampleRate: sampleRate)
      XCTAssertEqual(
        loudness(processed), SoundCatalog.loudnessTargetDB, accuracy: 0.8,
        "振幅 \(amplitude) の正規化が目標から外れている")
    }
  }

  func testNormalizesPercussiveInput() throws {
    let count = Int(1.5 * sampleRate)
    let clicks = (0..<count).map { i -> Float in
      let phase = Double(i % Int(0.3 * sampleRate)) / sampleRate
      let decay = exp(-phase * 40)
      return Float(0.8 * decay * sin(2 * Double.pi * 900 * phase))
    }
    let processed = try SoundImport.process(clicks, sampleRate: sampleRate)
    XCTAssertEqual(loudness(processed), SoundCatalog.loudnessTargetDB, accuracy: 0.8)
  }

  func testSilentInputFails() {
    XCTAssertThrowsError(
      try SoundImport.process([Float](repeating: 0, count: Int(sampleRate)), sampleRate: sampleRate)
    ) { XCTAssertEqual($0 as? SoundImport.Failure, .silent) }
  }

  func testEmptyInputFails() {
    XCTAssertThrowsError(try SoundImport.process([], sampleRate: sampleRate)) {
      XCTAssertEqual($0 as? SoundImport.Failure, .silent)
    }
  }

  func testNonFiniteSamplesAreNeutralizedNotPropagated() throws {
    for index in [0, 24000, Int(1.5 * sampleRate) - 1] {
      for bad: Float in [.nan, .infinity, -.infinity] {
        var input = sine(seconds: 1.5)
        input[index] = bad
        let processed = try SoundImport.process(input, sampleRate: sampleRate)
        XCTAssertTrue(
          processed.samples.allSatisfy(\.isFinite), "取り込み後に非有限値が残っている (\(index)/\(bad))")
        let finalized = SoundRenderer.finalize(
          processed.samples, volume: SoundRenderer.defaultVolume, sampleRate: sampleRate)
        XCTAssertTrue(
          finalized.allSatisfy(\.isFinite), "マスタ末尾で非有限値が伝播した (\(index)/\(bad))")
      }
    }
  }

  func testNoiseFloorOnlyInputFails() {
    XCTAssertThrowsError(
      try SoundImport.process(sine(seconds: 1, amplitude: 1e-7), sampleRate: sampleRate)
    ) { XCTAssertEqual($0 as? SoundImport.Failure, .silent) }
  }
}
