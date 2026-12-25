import Foundation

struct AudioParam {
  static let zero = 0.0001

  private enum Ramp { case step, exponential, linear }
  private struct Event {
    let time: Double
    let value: Double
    let ramp: Ramp
  }
  private var events: [Event]

  init(_ value: Double, at time: Double) {
    events = [Event(time: time, value: value, ramp: .step)]
  }

  mutating func setValue(_ value: Double, at time: Double) {
    events.append(Event(time: time, value: value, ramp: .step))
  }

  mutating func rampExponentially(to value: Double, at time: Double) {
    events.append(Event(time: time, value: value, ramp: .exponential))
  }

  mutating func rampLinearly(to value: Double, at time: Double) {
    events.append(Event(time: time, value: value, ramp: .linear))
  }

  func value(at time: Double) -> Double {
    let first = events[0]
    if time <= first.time { return first.value }
    var i = 0
    while i + 1 < events.count, events[i + 1].time <= time { i += 1 }
    guard i + 1 < events.count else { return events[i].value }
    let next = events[i + 1]
    let t0 = events[i].time
    let v0 = events[i].value
    switch next.ramp {
    case .step:
      return v0
    case .exponential:
      guard next.time > t0, v0 > 0, next.value > 0 else { return next.value }
      return v0 * pow(next.value / v0, (time - t0) / (next.time - t0))
    case .linear:
      guard next.time > t0 else { return next.value }
      return v0 + (next.value - v0) * (time - t0) / (next.time - t0)
    }
  }
}

public enum Waveform: Hashable {
  case sine, square, triangle, sawtooth

  func sample(phase: Double, frequency: Double, sampleRate: Double) -> Double {
    switch self {
    case .sine:
      return sin(phase)
    case .square:
      var sum = 0.0
      var k = 1.0
      let nyquist = sampleRate / 2
      while k * frequency < nyquist {
        sum += sin(k * phase) / k
        k += 2
      }
      return sum * (4 / Double.pi)
    case .triangle:
      var sum = 0.0
      var k = 1.0
      var sign = 1.0
      let nyquist = sampleRate / 2
      while k * frequency < nyquist {
        sum += sign * sin(k * phase) / (k * k)
        sign = -sign
        k += 2
      }
      return sum * (8 / (Double.pi * Double.pi))
    case .sawtooth:
      var sum = 0.0
      var k = 1.0
      let nyquist = sampleRate / 2
      while k * frequency < nyquist {
        sum += sin(k * phase) / k
        k += 1
      }
      return sum * (2 / Double.pi)
    }
  }
}

public enum FilterKind: Hashable { case lowpass, highpass, bandpass }

struct Biquad {
  struct Coefficients: Equatable {
    let b0, b1, b2, a1, a2: Double
  }

  static func coefficients(
    kind: FilterKind, frequency: Double, q: Double, sampleRate: Double
  ) -> Coefficients {
    let nyquist = sampleRate / 2
    let f0 = min(max(frequency, 1), nyquist * 0.999)
    let w0 = 2 * Double.pi * f0 / sampleRate
    let cosW = cos(w0)
    let sinW = sin(w0)
    let alpha: Double
    switch kind {
    case .lowpass, .highpass: alpha = sinW / (2 * pow(10, q / 20))
    case .bandpass: alpha = sinW / (2 * max(q, 0.0001))
    }
    let a0 = 1 + alpha
    let a1 = -2 * cosW
    let a2 = 1 - alpha
    let b0: Double
    let b1: Double
    let b2: Double
    switch kind {
    case .lowpass:
      b0 = (1 - cosW) / 2
      b1 = 1 - cosW
      b2 = (1 - cosW) / 2
    case .highpass:
      b0 = (1 + cosW) / 2
      b1 = -(1 + cosW)
      b2 = (1 + cosW) / 2
    case .bandpass:
      b0 = alpha
      b1 = 0
      b2 = -alpha
    }
    return Coefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
  }

  private var x1 = 0.0
  private var x2 = 0.0
  private var y1 = 0.0
  private var y2 = 0.0

  mutating func process(_ x: Double, _ c: Coefficients) -> Double {
    let y = c.b0 * x + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
    x2 = x1
    x1 = x
    y2 = y1
    y1 = y
    return y
  }
}

struct WhiteNoise {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> Double {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= (z >> 31)
    return Double(z >> 11) * (1.0 / 9_007_199_254_740_992.0) * 2 - 1
  }
}

enum DynamicsCompressor {
  static let threshold = -24.0
  static let knee = 30.0
  static let ratio = 12.0
  static let attack = 0.003
  static let release = 0.25

  static let kneeEnd = threshold + knee

  static func curve(inputDB x: Double) -> Double {
    if x < threshold { return x }
    if x <= kneeEnd {
      let over = x - threshold
      return x + (1 / ratio - 1) * over * over / (2 * knee)
    }
    return curve(inputDB: kneeEnd) + (x - kneeEnd) / ratio
  }

  static let makeupGain = pow(pow(10, curve(inputDB: 0) / 20), -0.6)

  static func apply(to samples: inout [Double], sampleRate: Double) {
    let coefAttack = exp(-1 / (attack * sampleRate))
    let coefRelease = exp(-1 / (release * sampleRate))
    var state = 0.0
    for i in samples.indices {
      let level = 20 * log10(max(abs(samples[i]), 1e-9))
      let target = curve(inputDB: level) - level
      let coef = target < state ? coefAttack : coefRelease
      state = target + (state - target) * coef
      samples[i] *= pow(10, state / 20) * makeupGain
    }
  }
}
