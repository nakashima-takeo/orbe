import Foundation

public struct SoundProgram: Hashable {
  public var components: [SoundComponent]
  public var effects: [SoundEffect]
  public var duration: Double
  public var trimDB: Double

  public init(
    components: [SoundComponent], effects: [SoundEffect] = [], duration: Double? = nil,
    trimDB: Double = 0
  ) {
    self.components = components
    self.effects = effects
    self.duration = duration ?? components.map(\.end).max() ?? 0
    self.trimDB = trimDB
  }
}

public struct LFO: Hashable {
  public var rate: Double
  public var depth: Double

  public init(rate: Double, depth: Double) {
    self.rate = rate
    self.depth = depth
  }

  func value(at t: Double) -> Double { sin(2 * Double.pi * rate * t) }

  func gainMultiplier(at t: Double) -> Double { 1 - depth * (1 - value(at: t)) / 2 }
}

public enum SoundComponent: Hashable {
  case tone(ToneSpec)
  case glide(GlideSpec)
  case fm(FMSpec)
  case noise(NoiseSpec)

  var end: Double {
    switch self {
    case .tone(let s): return s.end
    case .glide(let s): return s.end
    case .fm(let s): return s.end
    case .noise(let s): return s.end
    }
  }

  var start: Double {
    switch self {
    case .tone(let s): return s.start
    case .glide(let s): return s.start
    case .fm(let s): return s.start
    case .noise(let s): return s.start
    }
  }
}

public struct ToneSpec: Hashable {
  public var frequency: Double
  public var detuneCents: Double
  public var start: Double
  public var duration: Double
  public var waveform: Waveform
  public var gain: Double
  public var envelope: Envelope
  public var lowpass: Double?
  public var pitchLFO: LFO?
  public var gainLFO: LFO?

  public init(
    frequency: Double, detuneCents: Double = 0, start: Double, duration: Double,
    waveform: Waveform = .sine, gain: Double, envelope: Envelope = .percussive(attack: 0.004),
    lowpass: Double? = nil, pitchLFO: LFO? = nil, gainLFO: LFO? = nil
  ) {
    self.frequency = frequency
    self.detuneCents = detuneCents
    self.start = start
    self.duration = duration
    self.waveform = waveform
    self.gain = gain
    self.envelope = envelope
    self.lowpass = lowpass
    self.pitchLFO = pitchLFO
    self.gainLFO = gainLFO
  }

  var end: Double { start + envelope.end(duration: duration) }
}

public struct GlideSpec: Hashable {
  public var from: Double
  public var to: Double
  public var detuneCents: Double
  public var start: Double
  public var duration: Double
  public var waveform: Waveform
  public var gain: Double
  public var overshoot: Double?
  public var envelope: Envelope
  public var pitchLFO: LFO?
  public var gainLFO: LFO?

  public init(
    from: Double, to: Double, detuneCents: Double = 0, start: Double, duration: Double,
    waveform: Waveform = .sine, gain: Double, overshoot: Double? = nil,
    envelope: Envelope = .gate(attack: 0.02, sustainFraction: 0.7, release: 0.15),
    pitchLFO: LFO? = nil, gainLFO: LFO? = nil
  ) {
    self.from = from
    self.to = to
    self.detuneCents = detuneCents
    self.start = start
    self.duration = duration
    self.waveform = waveform
    self.gain = gain
    self.overshoot = overshoot
    self.envelope = envelope
    self.pitchLFO = pitchLFO
    self.gainLFO = gainLFO
  }

  var end: Double { start + envelope.end(duration: duration) }
}

public struct FMSpec: Hashable {
  public var frequency: Double
  public var start: Double
  public var duration: Double
  public var ratio: Double
  public var index: Envelope
  public var gain: Double
  public var envelope: Envelope
  public var pitchLFO: LFO?
  public var gainLFO: LFO?

  public init(
    frequency: Double, start: Double, duration: Double, ratio: Double, index: Envelope,
    gain: Double, envelope: Envelope = .percussive(attack: 0.004), pitchLFO: LFO? = nil,
    gainLFO: LFO? = nil
  ) {
    self.frequency = frequency
    self.start = start
    self.duration = duration
    self.ratio = ratio
    self.index = index
    self.gain = gain
    self.envelope = envelope
    self.pitchLFO = pitchLFO
    self.gainLFO = gainLFO
  }

  var end: Double { start + envelope.end(duration: duration) }
}

public struct NoiseSpec: Hashable {
  public var start: Double
  public var duration: Double
  public var gain: Double
  public var kind: FilterKind
  public var cutoff: Envelope
  public var q: Double
  public var envelope: Envelope

  public init(
    start: Double, duration: Double, gain: Double, kind: FilterKind, cutoff: Envelope,
    q: Double = 0.8, envelope: Envelope = .percussive(attack: 0.01)
  ) {
    self.start = start
    self.duration = duration
    self.gain = gain
    self.kind = kind
    self.cutoff = cutoff
    self.q = q
    self.envelope = envelope
  }

  var end: Double { start + envelope.end(duration: duration) }
}

extension SoundCatalog {
  public static func bell(_ f: Double, at t: Double, duration d: Double, gain g: Double)
    -> [SoundComponent]
  {
    let partials: [(ratio: Double, gain: Double)] = [(1.00, 1.00), (2.76, 0.35), (5.40, 0.12)]
    return partials.map { partial in
      let duration = partial.ratio > 1 ? d / (1 + partial.ratio * 0.35) : d
      return .tone(
        ToneSpec(
          frequency: f * partial.ratio, start: t, duration: duration, gain: g * partial.gain,
          envelope: .percussive(attack: 0.003)))
    }
  }

  public static func knock(_ f: Double, at t: Double, duration d: Double, gain g: Double)
    -> [SoundComponent]
  {
    [
      .tone(
        ToneSpec(
          frequency: f, start: t, duration: d, gain: g, envelope: .percussive(attack: 0.002))),
      .tone(
        ToneSpec(
          frequency: f * 4, start: t, duration: d * 0.3, gain: g * 0.4,
          envelope: .percussive(attack: 0.002))),
      .noise(
        NoiseSpec(
          start: t, duration: 0.03, gain: g * 0.5, kind: .bandpass,
          cutoff: .constant(min(f * 6, 8000)), q: 1)),
    ]
  }

  public static func piano(_ f: Double, at t: Double, duration d: Double, gain g: Double)
    -> [SoundComponent]
  {
    let gains = [1.00, 0.50, 0.28, 0.16, 0.09, 0.05]
    var out: [SoundComponent] = gains.indices.map { i in
      let n = Double(i + 1)
      let ratio = n * (1 + 0.0004 * n * n)
      return .tone(
        ToneSpec(
          frequency: f * ratio, start: t, duration: d / (1 + n * 0.45), gain: g * gains[i],
          envelope: .percussive(attack: 0.002)))
    }
    out.append(
      .noise(
        NoiseSpec(
          start: t, duration: 0.015, gain: g * 0.25, kind: .highpass, cutoff: .constant(2500),
          q: 0.5, envelope: .percussive(attack: 0.001))))
    return out
  }
}
