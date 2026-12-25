import Foundation

public enum SoundRenderer {
  public static let defaultVolume = 90

  private static let minVolume = 5.0
  private static let minLevel = 0.05

  public static func level(forVolume volume: Int) -> Double {
    pow(minLevel, (100 - Double(volume)) / (100 - minVolume))
  }

  public static func render(
    family: NotificationSound, event: AgentSoundEvent, volume: Int, sampleRate: Double
  ) -> [Float] {
    render(
      program: SoundCatalog.program(family, event), volume: volume, sampleRate: sampleRate,
      seedKey: "\(family.rawValue)/\(event.rawValue)")
  }

  public static func render(
    program: SoundProgram, volume: Int, sampleRate: Double, seedKey: String
  ) -> [Float] {
    let frameCount = max(1, Int((program.duration * sampleRate).rounded(.up)))
    var buffer = [Double](repeating: 0, count: frameCount)

    for (index, component) in program.components.enumerated() {
      switch component {
      case .tone(let spec): renderTone(spec, into: &buffer, sampleRate: sampleRate)
      case .glide(let spec): renderGlide(spec, into: &buffer, sampleRate: sampleRate)
      case .fm(let spec): renderFM(spec, into: &buffer, sampleRate: sampleRate)
      case .noise(let spec):
        renderNoise(
          spec, into: &buffer, sampleRate: sampleRate, seed: noiseSeed(key: seedKey, index: index))
      }
    }

    if program.trimDB != 0 {
      let trim = pow(10, program.trimDB / 20)
      for i in buffer.indices { buffer[i] *= trim }
    }
    for effect in program.effects { effect.apply(to: &buffer, sampleRate: sampleRate) }

    finalize(&buffer, volume: volume, sampleRate: sampleRate)
    return buffer.map { Float($0) }
  }

  public static func finalize(_ samples: [Float], volume: Int, sampleRate: Double) -> [Float] {
    var buffer = samples.map { Double($0) }
    finalize(&buffer, volume: volume, sampleRate: sampleRate)
    return buffer.map { Float($0) }
  }

  private static func finalize(_ buffer: inout [Double], volume: Int, sampleRate: Double) {
    let level = Self.level(forVolume: volume)
    for i in buffer.indices { buffer[i] *= level }
    DynamicsCompressor.apply(to: &buffer, sampleRate: sampleRate)
  }

  private static func noiseSeed(key: String, index: Int) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in key.utf8 {
      hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
    }
    return (hash ^ UInt64(index &+ 1)) &* 0x100_0000_01b3
  }

  private static func frames(
    from start: Double, to end: Double, rate: Double, count: Int
  ) -> Range<Int> {
    let first = max(0, Int(start * rate))
    let last = min(count, Int((end * rate).rounded(.up)))
    return first < last ? first..<last : 0..<0
  }

  private static func detuneRatio(_ cents: Double) -> Double { pow(2, cents / 1200) }

  private static func renderTone(_ s: ToneSpec, into buffer: inout [Double], sampleRate: Double) {
    let gain = s.envelope.automation(start: s.start, duration: s.duration, scale: s.gain)
    let frequency = max(s.frequency * detuneRatio(s.detuneCents), 1)
    let coefficients = s.lowpass.map {
      Biquad.coefficients(kind: .lowpass, frequency: $0, q: 1, sampleRate: sampleRate)
    }
    var filter = Biquad()
    var phase = 0.0
    for i in frames(from: s.start, to: s.end, rate: sampleRate, count: buffer.count) {
      let t = Double(i) / sampleRate
      var instant = frequency
      if let lfo = s.pitchLFO { instant = max(instant + lfo.depth * lfo.value(at: t - s.start), 1) }
      var sample =
        s.waveform.sample(phase: phase, frequency: instant, sampleRate: sampleRate)
        * gain.value(at: t)
      if let lfo = s.gainLFO { sample *= lfo.gainMultiplier(at: t - s.start) }
      if let coefficients { sample = filter.process(sample, coefficients) }
      buffer[i] += sample
      phase += 2 * Double.pi * instant / sampleRate
    }
  }

  private static func renderGlide(_ s: GlideSpec, into buffer: inout [Double], sampleRate: Double) {
    let ratio = detuneRatio(s.detuneCents)
    var frequency = AudioParam(s.from * ratio, at: s.start)
    if let overshoot = s.overshoot {
      frequency.rampExponentially(to: s.to * ratio * overshoot, at: s.start + s.duration * 0.6)
    }
    frequency.rampExponentially(to: s.to * ratio, at: s.start + s.duration)
    let gain = s.envelope.automation(start: s.start, duration: s.duration, scale: s.gain)

    var phase = 0.0
    for i in frames(from: s.start, to: s.end, rate: sampleRate, count: buffer.count) {
      let t = Double(i) / sampleRate
      var instant = frequency.value(at: t)
      if let lfo = s.pitchLFO { instant += lfo.depth * lfo.value(at: t - s.start) }
      instant = max(instant, 1)
      var sample =
        s.waveform.sample(phase: phase, frequency: instant, sampleRate: sampleRate)
        * gain.value(at: t)
      if let lfo = s.gainLFO { sample *= lfo.gainMultiplier(at: t - s.start) }
      buffer[i] += sample
      phase += 2 * Double.pi * instant / sampleRate
    }
  }

  private static func renderFM(_ s: FMSpec, into buffer: inout [Double], sampleRate: Double) {
    let index = s.index.automation(start: s.start, duration: s.duration)
    let gain = s.envelope.automation(start: s.start, duration: s.duration, scale: s.gain)

    var carrierPhase = 0.0
    var modulatorPhase = 0.0
    let modulatorStep = 2 * Double.pi * s.frequency * s.ratio / sampleRate
    for i in frames(from: s.start, to: s.end, rate: sampleRate, count: buffer.count) {
      let t = Double(i) / sampleRate
      var sample = sin(carrierPhase) * gain.value(at: t)
      if let lfo = s.gainLFO { sample *= lfo.gainMultiplier(at: t - s.start) }
      buffer[i] += sample
      var instant = s.frequency + s.frequency * index.value(at: t) * sin(modulatorPhase)
      if let lfo = s.pitchLFO { instant += lfo.depth * lfo.value(at: t - s.start) }
      carrierPhase += 2 * Double.pi * instant / sampleRate
      modulatorPhase += modulatorStep
    }
  }

  private static func renderNoise(
    _ s: NoiseSpec, into buffer: inout [Double], sampleRate: Double, seed: UInt64
  ) {
    let cutoff = s.cutoff.automation(start: s.start, duration: s.duration)
    let gain = s.envelope.automation(start: s.start, duration: s.duration, scale: s.gain)
    let fixed = s.cutoff.constantValue.map {
      Biquad.coefficients(kind: s.kind, frequency: $0, q: s.q, sampleRate: sampleRate)
    }

    var noise = WhiteNoise(seed: seed)
    var filter = Biquad()
    for i in frames(from: s.start, to: s.end, rate: sampleRate, count: buffer.count) {
      let t = Double(i) / sampleRate
      let coefficients =
        fixed
        ?? Biquad.coefficients(
          kind: s.kind, frequency: cutoff.value(at: t), q: s.q, sampleRate: sampleRate)
      buffer[i] += filter.process(noise.next(), coefficients) * gain.value(at: t)
    }
  }
}
