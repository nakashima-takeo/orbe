import XCTest

@testable import OrbeSound

final class SoundRendererTests: XCTestCase {
  private let sampleRate = 48000.0

  private func render(_ program: SoundProgram, volume: Int = 70) -> [Float] {
    SoundRenderer.render(
      program: program, volume: volume, sampleRate: sampleRate, seedKey: "test")
  }

  private func tone(
    _ frequency: Double, detuneCents: Double = 0, gainLFO: LFO? = nil
  ) -> SoundProgram {
    SoundProgram(components: [
      .tone(
        ToneSpec(
          frequency: frequency, detuneCents: detuneCents, start: 0, duration: 0.4,
          waveform: .sine, gain: 0.2,
          envelope: .gate(attack: 0.01, sustainFraction: 0.9, release: 0.05), gainLFO: gainLFO))
    ])
  }

  func testDetuneShiftsTheSpectralPeak() {
    let detuned = SoundAnalysis.spectralPeaks(
      render(tone(1000, detuneCents: 200)), sampleRate: sampleRate, count: 1)
    let expected = 1000 * pow(2, 200.0 / 1200)
    XCTAssertEqual(
      detuned.first?.frequency ?? 0, expected, accuracy: sampleRate / 4096 + 1)
  }

  func testGainLFOModulatesAmplitudeAtItsRate() {
    let samples = render(tone(1000, gainLFO: LFO(rate: 5, depth: 1)))
    func windowRMS(_ center: Double) -> Double {
      let range = Int((center - 0.01) * sampleRate)..<Int((center + 0.01) * sampleRate)
      let sum = samples[range].reduce(0.0) { $0 + Double($1) * Double($1) }
      return (sum / Double(range.count)).squareRoot()
    }
    let crest = windowRMS(0.05)
    let trough = windowRMS(0.15)
    XCTAssertGreaterThan(crest, 0.01, "山では鳴っている")
    XCTAssertLessThan(trough, crest * 0.1, "谷では深さぶん沈む")
  }

  func testDelayTailSoundsBeyondTheComponents() {
    let dry = SoundProgram(components: [
      .tone(ToneSpec(frequency: 800, start: 0, duration: 0.1, gain: 0.2))
    ])
    let wet = SoundProgram(
      components: dry.components,
      effects: [.delay(time: 0.3, feedback: 0.5, damping: 6000, mix: 0.8)],
      duration: 1.2)
    let samples = render(wet)
    XCTAssertEqual(samples.count, Int((1.2 * sampleRate).rounded(.up)), "テール込みの全長で書く")
    let tail = samples[Int(0.3 * sampleRate)...]
    XCTAssertGreaterThan(tail.map(abs).max() ?? 0, 0.005, "テールが鳴っている")
    let dryTail = render(dry)
    XCTAssertEqual(
      Double(dryTail.count) / sampleRate, dry.duration, accuracy: 0.001,
      "エフェクト無しの全長は部品の発音終了まで")
  }

  private func zeroCrossings(_ samples: [Float], in range: Range<Int>) -> Int {
    var count = 0
    for i in range.dropFirst() where (samples[i - 1] < 0) != (samples[i] < 0) { count += 1 }
    return count
  }

  private func estimatedFrequency(of samples: [Float], from: Double, to: Double) -> Double {
    let range = Int(from * sampleRate)..<min(samples.count, Int(to * sampleRate))
    return Double(zeroCrossings(samples, in: range)) / (2 * (to - from))
  }

  private func peaks(of samples: ArraySlice<Float>, count: Int = 8) -> [SoundAnalysis.SpectralPeak]
  {
    SoundAnalysis.spectralPeaks(Array(samples), sampleRate: sampleRate, count: count)
  }

  private func glide(from: Double, to: Double, detuneCents: Double = 0, overshoot: Double? = nil)
    -> SoundProgram
  {
    SoundProgram(components: [
      .glide(
        GlideSpec(
          from: from, to: to, detuneCents: detuneCents, start: 0, duration: 0.4, gain: 0.2,
          overshoot: overshoot))
    ])
  }

  func testGlideMovesFromStartFrequencyToTarget() {
    let samples = render(glide(from: 300, to: 900))
    XCTAssertEqual(estimatedFrequency(of: samples, from: 0, to: 0.02), 300, accuracy: 30)
    XCTAssertEqual(estimatedFrequency(of: samples, from: 0.40, to: 0.45), 900, accuracy: 15)
  }

  func testGlideOvershootRisesAboveTheTargetBeforeSettling() {
    let samples = render(glide(from: 300, to: 900, overshoot: 1.5))
    XCTAssertGreaterThan(
      estimatedFrequency(of: samples, from: 0.22, to: 0.26), 1000, "経由点で to を超える")
    XCTAssertEqual(
      estimatedFrequency(of: samples, from: 0.40, to: 0.45), 900, accuracy: 15, "最後は to へ落ち着く")
  }

  func testGlideDetuneScalesTheWholeTrajectory() {
    let base = render(glide(from: 300, to: 900))
    let detuned = render(glide(from: 300, to: 900, detuneCents: 200))
    let ratio =
      Double(zeroCrossings(detuned, in: detuned.indices))
      / Double(zeroCrossings(base, in: base.indices))
    XCTAssertEqual(ratio, pow(2, 200.0 / 1200), accuracy: 0.01)
  }

  private func fm(index: Envelope, duration: Double = 0.5) -> SoundProgram {
    SoundProgram(components: [
      .fm(FMSpec(frequency: 440, start: 0, duration: duration, ratio: 2, index: index, gain: 0.2))
    ])
  }

  func testFMWithNearZeroIndexIsAPureCarrier() {
    let found = SoundAnalysis.spectralPeaks(
      render(fm(index: .constant(0))), sampleRate: sampleRate, count: 5)
    XCTAssertFalse(found.isEmpty)
    for peak in found {
      XCTAssertEqual(peak.frequency, 440, accuracy: 50, "キャリア以外のピーク: \(found)")
    }
  }

  func testFMIndexRaisesTheUpperSideband() {
    let found = SoundAnalysis.spectralPeaks(
      render(fm(index: .constant(2))), sampleRate: sampleRate, count: 5)
    let resolution = sampleRate / 4096
    XCTAssertTrue(
      found.contains { abs($0.frequency - 1320) < resolution + 5 && $0.levelDB > -10 },
      "上側波帯 1320 Hz が立たない: \(found)")
  }

  func testFMIndexEnvelopeFadesTheSidebandsOverTime() {
    let samples = render(fm(index: .sweep(from: 5, to: 0.02, endFraction: 0.35), duration: 1.0))
    let window = 4096
    func sidebandLevel(_ peaks: [SoundAnalysis.SpectralPeak]) -> Double {
      peaks.filter { abs($0.frequency - 1320) < 30 }.map(\.levelDB).max() ?? -60
    }
    let head = sidebandLevel(peaks(of: samples[0..<window]))
    let tailStart = Int(1.0 * sampleRate) - window
    let tail = sidebandLevel(peaks(of: samples[tailStart..<(tailStart + window)]))
    XCTAssertGreaterThan(head, -20, "前半窓に側波帯が立たない")
    XCTAssertLessThan(tail, -40, "終端窓で側波帯が消えない")
  }

  func testToneLowpassAttenuatesHarmonicsAboveTheCutoff() {
    func harmonicLevel(lowpass: Double?) -> Double {
      let program = SoundProgram(components: [
        .tone(
          ToneSpec(
            frequency: 500, start: 0, duration: 0.4, waveform: .sawtooth, gain: 0.2,
            envelope: .gate(attack: 0.01, sustainFraction: 0.9, release: 0.05), lowpass: lowpass))
      ])
      let samples = render(program)
      return peaks(of: samples[...]).filter { abs($0.frequency - 2000) < 30 }
        .map(\.levelDB).max() ?? -60
    }
    let open = harmonicLevel(lowpass: nil)
    XCTAssertGreaterThan(open, -16, "フィルタ無しでは第 4 倍音が立つ")
    XCTAssertLessThan(harmonicLevel(lowpass: 1000), open - 8, "lowpass で大きく落ちる")
  }

  func testNoiseCutoffSweepRaisesTheBandOverTime() {
    let program = SoundProgram(components: [
      .noise(
        NoiseSpec(
          start: 0, duration: 0.6, gain: 0.3, kind: .bandpass,
          cutoff: .sweep(from: 500, to: 4000), q: 2,
          envelope: .gate(attack: 0.01, sustainFraction: 0.95, release: 0.05)))
    ])
    let samples = render(program)
    let head = zeroCrossings(samples, in: 0..<Int(0.1 * sampleRate))
    let tail = zeroCrossings(samples, in: Int(0.5 * sampleRate)..<Int(0.6 * sampleRate))
    XCTAssertGreaterThan(tail, head, "後半窓のゼロ交差率が上がらない")
  }

  func testConstantCutoffMatchesThePerSampleCoefficientPath() {
    func rendered(cutoff: Envelope) -> [Float] {
      SoundRenderer.render(
        program: SoundProgram(components: [
          .noise(NoiseSpec(start: 0, duration: 0.3, gain: 0.3, kind: .bandpass, cutoff: cutoff))
        ]), volume: 70, sampleRate: sampleRate, seedKey: "same")
    }
    let fixed = rendered(cutoff: .constant(1200))
    let variable = rendered(cutoff: .sweep(from: 1200, to: 1200 * (1 + 1e-10)))
    XCTAssertEqual(fixed.count, variable.count)
    let maxDiff = zip(fixed, variable).map { abs(Double($0) - Double($1)) }.max() ?? .infinity
    XCTAssertLessThan(maxDiff, 1e-6)
  }

  func testIdenticalNoiseComponentsGetIndependentNoise() {
    func rms(componentCount: Int) -> Double {
      let spec = NoiseSpec(
        start: 0, duration: 0.3, gain: 0.1, kind: .bandpass, cutoff: .constant(1200))
      let program = SoundProgram(
        components: Array(repeating: SoundComponent.noise(spec), count: componentCount))
      return SoundAnalysis.rmsDB(
        SoundRenderer.render(program: program, volume: 5, sampleRate: sampleRate, seedKey: "mix"))
    }
    XCTAssertEqual(rms(componentCount: 2) - rms(componentCount: 1), 3.01, accuracy: 1.0)
  }

  func testPitchLFOSwingsTheInstantFrequencyByDepth() {
    func program(lfo: LFO?) -> SoundProgram {
      SoundProgram(components: [
        .tone(
          ToneSpec(
            frequency: 1000, start: 0, duration: 0.4, gain: 0.2,
            envelope: .gate(attack: 0.01, sustainFraction: 0.9, release: 0.05), pitchLFO: lfo))
      ])
    }
    let still = render(program(lfo: nil))
    XCTAssertEqual(estimatedFrequency(of: still, from: 0.04, to: 0.06), 1000, accuracy: 30)
    XCTAssertEqual(estimatedFrequency(of: still, from: 0.14, to: 0.16), 1000, accuracy: 30)
    let vibrato = render(program(lfo: LFO(rate: 5, depth: 100)))
    XCTAssertGreaterThan(estimatedFrequency(of: vibrato, from: 0.04, to: 0.06), 1050, "山窓")
    XCTAssertLessThan(estimatedFrequency(of: vibrato, from: 0.14, to: 0.16), 950, "谷窓")
  }

  func testProgramDurationTruncatesAndExcludesOutOfRangeComponents() {
    let truncated = render(
      SoundProgram(
        components: [.tone(ToneSpec(frequency: 700, start: 0, duration: 0.5, gain: 0.2))],
        duration: 0.1))
    XCTAssertEqual(truncated.count, Int((0.1 * sampleRate).rounded(.up)))
    XCTAssertGreaterThan(truncated.map(abs).max() ?? 0, 0, "打ち切りまでは鳴る")
    let silent = render(
      SoundProgram(
        components: [.tone(ToneSpec(frequency: 700, start: 0.5, duration: 0.2, gain: 0.2))],
        duration: 0.5))
    XCTAssertEqual(silent.map(abs).max(), 0, "範囲外の部品は 1 サンプルも書かない")
  }

  func testProgramRenderIsDeterministic() {
    let program = SoundProgram(
      components: [
        .noise(
          NoiseSpec(
            start: 0, duration: 0.3, gain: 0.2, kind: .bandpass, cutoff: .sweep(from: 800, to: 2000)
          ))
      ],
      effects: [.delay(time: 0.1, feedback: 0.3, damping: 4000, mix: 0.5)],
      duration: 0.8)
    let first = SoundRenderer.render(
      program: program, volume: 70, sampleRate: sampleRate, seedKey: "same")
    let second = SoundRenderer.render(
      program: program, volume: 70, sampleRate: sampleRate, seedKey: "same")
    XCTAssertEqual(first, second, "同一入力・同一 seedKey は同一波形")
    let other = SoundRenderer.render(
      program: program, volume: 70, sampleRate: sampleRate, seedKey: "different")
    XCTAssertNotEqual(first, other, "seedKey が違えばノイズ列も違う")
  }

  func testVolumeMappingPinsBothEnds() {
    XCTAssertEqual(SoundRenderer.level(forVolume: 5), 0.05, accuracy: 1e-12)
    XCTAssertEqual(SoundRenderer.level(forVolume: 100), 1.0, accuracy: 1e-12)
  }

  func testVolumeMappingIsEvenlySpacedInDecibels() {
    for volume in stride(from: 5, through: 95, by: 5) {
      let step =
        20
        * log10(SoundRenderer.level(forVolume: volume + 5) / SoundRenderer.level(forVolume: volume))
      XCTAssertEqual(step, 1.3695, accuracy: 1e-4, "\(volume)→\(volume + 5)% の効きが等間隔でない")
    }
  }

  func testFinalizeAppliesVolumeBeforeTheCompressor() {
    let samples = (0..<Int(0.5 * sampleRate)).map {
      Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / sampleRate))
    }
    let loud = SoundRenderer.finalize(samples, volume: 100, sampleRate: sampleRate)
    let quiet = SoundRenderer.finalize(samples, volume: 20, sampleRate: sampleRate)
    let loudPeak = loud.map { abs($0) }.max() ?? 0
    let quietPeak = quiet.map { abs($0) }.max() ?? 0
    let ratio = Float(SoundRenderer.level(forVolume: 20))
    XCTAssertLessThan(quietPeak, loudPeak)
    XCTAssertGreaterThan(quietPeak, loudPeak * ratio * 1.02, "コンプレッサの後段なら厳密にこの比になる")
  }
}
