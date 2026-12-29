import Foundation

public struct Envelope: Hashable {
  public enum Curve: Hashable {
    case step
    case linear
    case exponential
  }

  public struct Point: Hashable {
    public var fraction: Double
    public var offset: Double
    public var value: Double
    public var curve: Curve

    public init(fraction: Double = 0, offset: Double = 0, value: Double, curve: Curve) {
      self.fraction = fraction
      self.offset = offset
      self.value = value
      self.curve = curve
    }

    func time(duration: Double) -> Double { fraction * duration + offset }
  }

  public var points: [Point]

  public init(points: [Point]) { self.points = points }

  public static func breakpoints(_ points: [Point]) -> Envelope { Envelope(points: points) }

  public static func percussive(attack: Double) -> Envelope {
    breakpoints([
      Point(value: 0, curve: .step),
      Point(offset: attack, value: 1, curve: .exponential),
      Point(fraction: 1, value: 0, curve: .exponential),
    ])
  }

  public static func adsr(attack: Double, decay: Double, sustain: Double, release: Double)
    -> Envelope
  {
    breakpoints([
      Point(value: 0, curve: .step),
      Point(offset: attack, value: 1, curve: .linear),
      Point(offset: attack + decay, value: sustain, curve: .exponential),
      Point(fraction: 1, value: sustain, curve: .step),
      Point(fraction: 1, offset: release, value: 0, curve: .linear),
    ])
  }

  public static func gate(attack: Double, sustainFraction: Double, release: Double) -> Envelope {
    breakpoints([
      Point(value: 0, curve: .step),
      Point(offset: attack, value: 1, curve: .exponential),
      Point(fraction: sustainFraction, value: 1, curve: .step),
      Point(fraction: 1, offset: release, value: 0, curve: .exponential),
    ])
  }

  public static func constant(_ value: Double) -> Envelope {
    breakpoints([Point(value: value, curve: .step)])
  }

  public static func sweep(from: Double, to: Double, endFraction: Double = 1) -> Envelope {
    breakpoints([
      Point(value: from, curve: .step),
      Point(fraction: endFraction, value: to, curve: .exponential),
    ])
  }

  func automation(start: Double, duration: Double, scale: Double = 1) -> AudioParam {
    func resolved(_ point: Point) -> Double {
      point.value == 0 ? AudioParam.zero : point.value * scale
    }
    guard let first = points.first else { return AudioParam(AudioParam.zero, at: start) }
    var param = AudioParam(resolved(first), at: start + first.time(duration: duration))
    for point in points.dropFirst() {
      let time = start + point.time(duration: duration)
      switch point.curve {
      case .step: param.setValue(resolved(point), at: time)
      case .linear: param.rampLinearly(to: resolved(point), at: time)
      case .exponential: param.rampExponentially(to: resolved(point), at: time)
      }
    }
    return param
  }

  func end(duration: Double) -> Double {
    max(duration, points.map { $0.time(duration: duration) }.max() ?? duration)
  }

  var constantValue: Double? {
    guard let value = points.first?.value, points.allSatisfy({ $0.value == value }) else {
      return nil
    }
    return value
  }
}
