import XCTest

@testable import OrbeSound

final class SoundEffectTests: XCTestCase {
  private let sampleRate = 48000.0

  private func impulse(length: Int) -> [Double] {
    var buffer = [Double](repeating: 0, count: length)
    buffer[0] = 1
    return buffer
  }

  private func windowPeak(_ buffer: [Double], around center: Int, width: Int = 200) -> Double {
    let range = max(0, center - width)..<min(buffer.count, center + width)
    return buffer[range].map(abs).max() ?? 0
  }

  func testDelayEchoesDecayByFeedback() {
    var buffer = impulse(length: Int(sampleRate))
    SoundEffect.delay(time: 0.1, feedback: 0.5, damping: 20000, mix: 1)
      .apply(to: &buffer, sampleRate: sampleRate)
    XCTAssertEqual(buffer[0], 1, accuracy: 1e-12, "原音（ドライ）は変えない")
    let echo1 = windowPeak(buffer, around: 4800)
    let echo2 = windowPeak(buffer, around: 9600)
    let echo3 = windowPeak(buffer, around: 14400)
    XCTAssertGreaterThan(echo1, 0.5, "1 回目の繰り返しが立つ")
    XCTAssertEqual(echo2 / echo1, 0.5, accuracy: 0.1, "繰り返しは feedback 比で減衰")
    XCTAssertEqual(echo3 / echo2, 0.5, accuracy: 0.1)
  }

  func testDelayWithZeroMixIsTransparent() {
    var buffer = impulse(length: 24000)
    let original = buffer
    SoundEffect.delay(time: 0.05, feedback: 0.6, damping: 8000, mix: 0)
      .apply(to: &buffer, sampleRate: sampleRate)
    XCTAssertEqual(buffer, original)
  }

  func testLowerDampingDarkensEchoes() {
    var bright = impulse(length: 24000)
    SoundEffect.delay(time: 0.1, feedback: 0.5, damping: 20000, mix: 1)
      .apply(to: &bright, sampleRate: sampleRate)
    var dark = impulse(length: 24000)
    SoundEffect.delay(time: 0.1, feedback: 0.5, damping: 500, mix: 1)
      .apply(to: &dark, sampleRate: sampleRate)
    XCTAssertLessThan(
      windowPeak(dark, around: 4800), windowPeak(bright, around: 4800),
      "インパルスの繰り返しは damping が低いほど鈍る")
  }
}
