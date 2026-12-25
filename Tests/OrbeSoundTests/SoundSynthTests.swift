import XCTest

@testable import OrbeSound

final class SoundSynthTests: XCTestCase {

  func testExponentialRampStartsAtPreviousEvent() {
    let attack = 0.004
    let duration = 0.5
    let gain = 0.15
    var param = AudioParam(AudioParam.zero, at: 0)
    param.rampExponentially(to: gain, at: attack)
    param.rampExponentially(to: AudioParam.zero, at: duration)

    XCTAssertEqual(param.value(at: 0), AudioParam.zero, accuracy: 1e-12, "起点は 0.0001（ゼロ代わり）")
    XCTAssertEqual(param.value(at: attack), gain, accuracy: 1e-12, "立ち上がりの端点")
    XCTAssertEqual(param.value(at: duration), AudioParam.zero, accuracy: 1e-12, "減衰の端点")
    XCTAssertEqual(param.value(at: duration + 1), AudioParam.zero, accuracy: 1e-12, "以降は保持")

    let middle = (attack + duration) / 2
    XCTAssertEqual(
      param.value(at: middle), (gain * AudioParam.zero).squareRoot(), accuracy: 1e-9,
      "減衰区間は a から d まで＝長さ d - a")
    XCTAssertNotEqual(
      param.value(at: duration / 2), (gain * AudioParam.zero).squareRoot(), accuracy: 1e-6,
      "区間長を d と取り違えたときの中点とは一致しない")
  }

  func testBandLimitedWaveformsDropHarmonicsAboveNyquist() {
    let phase = 0.7
    let square = Waveform.square.sample(phase: phase, frequency: 9000, sampleRate: 48000)
    XCTAssertEqual(square, 4 / Double.pi * sin(phase), accuracy: 1e-12, "矩形波は基音のみ")
    let triangle = Waveform.triangle.sample(phase: phase, frequency: 9000, sampleRate: 48000)
    XCTAssertEqual(triangle, 8 / (Double.pi * Double.pi) * sin(phase), accuracy: 1e-12)
  }

  func testHarmonicCountBoundaryIsStrictlyBelowNyquist() {
    let phase = 1.1
    XCTAssertEqual(
      Waveform.square.sample(phase: phase, frequency: 8000, sampleRate: 48000),
      4 / Double.pi * sin(phase), accuracy: 1e-12, "3f == Nyquist は足さない")
    XCTAssertEqual(
      Waveform.square.sample(phase: phase, frequency: 7000, sampleRate: 48000),
      4 / Double.pi * (sin(phase) + sin(3 * phase) / 3), accuracy: 1e-12, "3f < Nyquist は足す")
  }

  func testSawtoothHasAllHarmonicsBelowNyquist() {
    let phase = 0.9
    XCTAssertEqual(
      Waveform.sawtooth.sample(phase: phase, frequency: 9000, sampleRate: 48000),
      2 / Double.pi * (sin(phase) + sin(2 * phase) / 2), accuracy: 1e-12, "偶数次も足す")
    XCTAssertEqual(
      Waveform.sawtooth.sample(phase: phase, frequency: 13000, sampleRate: 48000),
      2 / Double.pi * sin(phase), accuracy: 1e-12)
  }

  func testBiquadReferenceCoefficients() {
    assertCoefficients(
      Biquad.coefficients(kind: .lowpass, frequency: 1000, q: 1, sampleRate: 48000),
      [0.0040424377, 0.0080848754, 0.0040424377, -1.8738932320, 0.8900629828])
    assertCoefficients(
      Biquad.coefficients(kind: .highpass, frequency: 1000, q: 0.5, sampleRate: 48000),
      [0.9379341189, -1.8758682378, 0.9379341189, -1.8678096100, 0.8839268655])
    assertCoefficients(
      Biquad.coefficients(kind: .bandpass, frequency: 1000, q: 1, sampleRate: 48000),
      [0.0612647677, 0, -0.0612647677, -1.8614084445, 0.8774704646])
  }

  func testCompressorStaticCurveRegions() {
    XCTAssertEqual(DynamicsCompressor.curve(inputDB: -60), -60, accuracy: 1e-12)
    XCTAssertEqual(DynamicsCompressor.curve(inputDB: -24), -24, accuracy: 1e-12)
    XCTAssertEqual(DynamicsCompressor.curve(inputDB: -9), -12.4375, accuracy: 1e-9)
    XCTAssertEqual(DynamicsCompressor.curve(inputDB: 18), -6.75, accuracy: 1e-9)
  }

  func testCompressorLiftsQuietSignalAndTamesLoudOne() {
    var quiet = [Double](repeating: 0.01, count: 4800)
    DynamicsCompressor.apply(to: &quiet, sampleRate: 48000)
    XCTAssertEqual(quiet.last!, 0.01 * DynamicsCompressor.makeupGain, accuracy: 1e-6)
    var loud = [Double](repeating: 0.9, count: 4800)
    DynamicsCompressor.apply(to: &loud, sampleRate: 48000)
    XCTAssertLessThan(
      loud.last! / quiet.last!, 45, "入力の 90 倍差が半分以下へ詰まる＝実際に圧縮している")
  }

  func testCompressorAttackDeepensGainReductionGradually() {
    var samples = [Double](repeating: 0.9, count: 4800)
    DynamicsCompressor.apply(to: &samples, sampleRate: 48000)
    XCTAssertGreaterThan(samples[0], 1.5, "先頭はまだ圧縮が効いていない（通り抜ける）")
    let rises = (1..<1440).contains { samples[$0] > samples[$0 - 1] + 1e-12 }
    XCTAssertFalse(rises, "attack 中は単調に沈む")
    XCTAssertEqual(samples[1440], samples.last!, accuracy: 1e-3, "30 ms（10τ）で定常")
    XCTAssertEqual(samples.last!, 0.647, accuracy: 5e-3, "定常値 = 静特性 × メイクアップ")
  }

  func testCompressorReleaseRecoversWithItsTimeConstant() {
    let loudCount = 9600
    var samples =
      [Double](repeating: 0.9, count: loudCount) + [Double](repeating: 0.01, count: 24000)
    DynamicsCompressor.apply(to: &samples, sampleRate: 48000)
    let quiet = Array(samples[loudCount...])
    let recovered = 0.01 * DynamicsCompressor.makeupGain
    XCTAssertLessThan(quiet.first!, recovered * 0.7, "遷移直後は残った圧縮で沈む")
    XCTAssertEqual(quiet[12000], 0.01301, accuracy: 5e-4, "250 ms 後の残りは遷移時の 1/e（dB）")
    let falls = (1..<quiet.count).contains { quiet[$0] < quiet[$0 - 1] - 1e-12 }
    XCTAssertFalse(falls, "release 中は単調に戻る")
  }

  private func assertCoefficients(
    _ c: Biquad.Coefficients, _ expected: [Double],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      [c.b0, c.b1, c.b2, c.a1, c.a2].count, expected.count, file: file, line: line)
    for (actual, want) in zip([c.b0, c.b1, c.b2, c.a1, c.a2], expected) {
      XCTAssertEqual(actual, want, accuracy: 1e-9, file: file, line: line)
    }
  }
}
