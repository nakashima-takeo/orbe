import XCTest

@testable import OrbeSound

final class EnvelopeTests: XCTestCase {

  func testADSRReachesEveryBreakpointAndHoldsSustain() {
    let sustain = 0.6
    let param = Envelope.adsr(attack: 0.05, decay: 0.1, sustain: sustain, release: 0.2)
      .automation(start: 0, duration: 1.0, scale: 1)
    XCTAssertEqual(param.value(at: 0), AudioParam.zero, accuracy: 1e-12)
    XCTAssertEqual(
      param.value(at: 0.025), (AudioParam.zero + 1) / 2, accuracy: 1e-9, "立ち上がりは線形")
    XCTAssertEqual(param.value(at: 0.05), 1, accuracy: 1e-12, "attack の端点")
    XCTAssertEqual(param.value(at: 0.15), sustain, accuracy: 1e-12, "decay の端点")
    XCTAssertEqual(param.value(at: 0.5), sustain, accuracy: 1e-12, "サステインを保持")
    XCTAssertEqual(param.value(at: 1.0), sustain, accuracy: 1e-12, "発音終了まで保持")
    XCTAssertEqual(
      param.value(at: 1.1), (sustain + AudioParam.zero) / 2, accuracy: 1e-9, "リリースは線形")
    XCTAssertEqual(param.value(at: 1.2), AudioParam.zero, accuracy: 1e-12, "リリースの端点")
  }

  func testGateHoldsBetweenAttackAndSustainFraction() {
    let duration = 0.4
    let gain = 0.12
    let param = Envelope.gate(attack: 0.02, sustainFraction: 0.7, release: 0.15)
      .automation(start: 0, duration: duration, scale: gain)
    XCTAssertEqual(param.value(at: 0.02), gain, accuracy: 1e-12)
    XCTAssertEqual(param.value(at: 0.15), gain, accuracy: 1e-12, "平坦区間")
    XCTAssertEqual(param.value(at: duration * 0.7), gain, accuracy: 1e-12)
    let middle = (duration * 0.7 + duration + 0.15) / 2
    XCTAssertEqual(
      param.value(at: middle), (gain * AudioParam.zero).squareRoot(), accuracy: 1e-9)
  }

  func testSweepMovesExponentiallyThenHolds() {
    let param = Envelope.sweep(from: 200, to: 800, endFraction: 0.5)
      .automation(start: 0, duration: 1.0)
    XCTAssertEqual(param.value(at: 0), 200, accuracy: 1e-12)
    XCTAssertEqual(param.value(at: 0.25), 400, accuracy: 1e-9, "指数の中点は幾何平均")
    XCTAssertEqual(param.value(at: 0.5), 800, accuracy: 1e-12)
    XCTAssertEqual(param.value(at: 0.9), 800, accuracy: 1e-12, "到達後は保持")
  }

  func testPointTimeMixesFractionAndOffset() {
    let envelope = Envelope.breakpoints([
      Envelope.Point(value: 0, curve: .step),
      Envelope.Point(fraction: 0.5, offset: 0.1, value: 1, curve: .linear),
    ])
    let param = envelope.automation(start: 0, duration: 2.0, scale: 1)
    XCTAssertEqual(param.value(at: 1.1), 1, accuracy: 1e-12, "0.5 * 2.0 + 0.1 = 1.1 で到達")
    XCTAssertLessThan(param.value(at: 1.0), 1, "手前ではまだ登り切っていない")

    let percussive = Envelope.percussive(attack: 0.1).automation(start: 0, duration: 2.0, scale: 1)
    XCTAssertEqual(percussive.value(at: 0.1), 1, accuracy: 1e-12, "attack は長さに対する比率ではなく秒")
    for t in [0.05, 1.05] {
      XCTAssertEqual(
        percussive.value(at: t), AudioParam.zero.squareRoot(), accuracy: 1e-9,
        "立ち上がりと減衰の中点は幾何平均: t=\(t)")
    }
  }

  func testEndCoversTheTailButNeverUndercutsDuration() {
    XCTAssertEqual(Envelope.percussive(attack: 0.004).end(duration: 0.5), 0.5, accuracy: 1e-12)
    XCTAssertEqual(
      Envelope.adsr(attack: 0.05, decay: 0.1, sustain: 0.6, release: 0.2).end(duration: 1.0),
      1.2, accuracy: 1e-12)
    XCTAssertEqual(Envelope.constant(700).end(duration: 0.3), 0.3, accuracy: 1e-12)
  }
}
