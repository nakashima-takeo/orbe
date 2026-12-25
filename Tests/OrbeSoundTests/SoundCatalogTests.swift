import XCTest

@testable import OrbeSound

final class SoundCatalogTests: XCTestCase {
  private let sampleRate = 48000.0

  func testDurations() {
    for family in NotificationSound.allCases {
      for event in AgentSoundEvent.allCases {
        let duration = SoundCatalog.duration(family, event)
        XCTAssertGreaterThan(duration, 0.05, "\(family)/\(event)")
        XCTAssertLessThanOrEqual(duration, 2.2, "\(family)/\(event)")
      }
    }
    XCTAssertEqual(SoundCatalog.duration(.deep, .done), 2.00, accuracy: 1e-9)
    XCTAssertEqual(SoundCatalog.duration(.emblem, .done), 2.02, accuracy: 1e-9, "最長")
    XCTAssertEqual(
      SoundCatalog.duration(.reply, .done), 0.73, accuracy: 1e-9, "glide は release ぶん伸びる")
  }

  func testEveryFamilyAndEventProducesADistinctSound() {
    var signatures: Set<SoundProgram> = []
    for family in NotificationSound.allCases {
      for event in AgentSoundEvent.allCases {
        var signature = SoundCatalog.program(family, event)
        signature.trimDB = 0
        signatures.insert(signature)
      }
    }
    XCTAssertEqual(signatures.count, 24, "案 × イベントの配線が重複している")
  }

  func testRenderedWaveformsAreFiniteAndUnclipped() {
    for family in NotificationSound.allCases {
      for event in AgentSoundEvent.allCases {
        let samples = SoundRenderer.render(
          family: family, event: event, volume: 100, sampleRate: sampleRate)
        let expected = Int((SoundCatalog.duration(family, event) * sampleRate).rounded(.up))
        XCTAssertEqual(samples.count, expected, "\(family)/\(event) の長さ")
        var peak: Float = 0
        var finite = true
        for sample in samples {
          if !sample.isFinite { finite = false }
          peak = max(peak, abs(sample))
        }
        XCTAssertTrue(finite, "\(family)/\(event) に NaN / Inf")
        XCTAssertGreaterThan(peak, 0.001, "\(family)/\(event) が無音")
        XCTAssertLessThanOrEqual(peak, 1, "\(family)/\(event) がクリップ")
      }
    }
  }

  func testVolumeIsAppliedBeforeTheCompressor() {
    let loud = SoundRenderer.render(
      family: .glass, event: .done, volume: 100, sampleRate: sampleRate)
    let quiet = SoundRenderer.render(
      family: .glass, event: .done, volume: 20, sampleRate: sampleRate)
    XCTAssertEqual(loud.count, quiet.count)
    let loudPeak = loud.map { abs($0) }.max() ?? 0
    let quietPeak = quiet.map { abs($0) }.max() ?? 0
    let ratio = Float(SoundRenderer.level(forVolume: 20))
    XCTAssertLessThan(quietPeak, loudPeak)
    XCTAssertGreaterThan(
      quietPeak, loudPeak * ratio * 1.02, "コンプレッサの後段なら厳密にこの比になる")
  }

  func testLoudnessOfEverySoundStaysAligned() {
    for family in NotificationSound.allCases {
      for event in AgentSoundEvent.allCases {
        let samples = SoundRenderer.render(
          family: family, event: event, volume: SoundRenderer.defaultVolume,
          sampleRate: sampleRate)
        let loud = SoundAnalysis.maxShortTermRMSDB(samples, sampleRate: sampleRate)
        XCTAssertEqual(
          loud, SoundCatalog.loudnessTargetDB, accuracy: 0.8,
          "\(family)/\(event) の音量が揃っていない (\(loud) dBFS)")
      }
    }
  }
}
